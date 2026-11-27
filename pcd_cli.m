function pcd_cli(varargin)
%PCD_CLI 被动空化检测（PCD）的命令行入口：无前端，靠参数完成采集与闭环。
%
% 本文件是项目唯一的运行入口。它只做三件事：
%   1) 解析命令行参数；2) 提供一个「无界面输出适配层」；3) 拿运行锁后调用算法层。
% 真正的采集、信号分析、闭环调压、数据落盘和作图都在 src/core/ 与 src/io/ 里，
% 本文件不重复实现任何业务逻辑，方便产品化后最小维护。
%
% 用法（MATLAB 命令行，或matlab -batch "pcd_cli(...)"）：
%
%   pcd_cli selftest
%       不接仪器的采集链自检：解码、削顶判定、参数、绘图、存盘路径都会验一遍。
%
%   pcd_cli config --show
%       查看当前仪器配置与配置文件路径。
%   pcd_cli config --auto
%       扫描本机 VISA 资源，自动识别 DHO814 / DG2052 并保存地址。
%
%   pcd_cli oneshot --freq 1.5 --volt 100 --prf 100 --ncycle 1000 --npts 100000
%       开环发一帧、收一帧，写 raw.mat 与分析图（不做闭环）。
%
%   pcd_cli run --mode feedback --freq 1.5 --volt 100 --prf 100 --duration 30
%       闭环实验。mode 可选：before（无微泡）、open_mb（有微泡开环）、
%       feedback/during（基线 + 闭环）。闭环时还会用到下列参数：
%         --base 100 --max 120 --step 5      假超声电压、闭环上限、每次调压步长 (mVpp)
%         --target 2 --iclimit 1            SC 目标 dB 与 IC 上限 dB
%         --ctrl 2f_window_sum              控制量：2f 窗求和 / 峰 / 底
%         --gain 40                         功放倍率（只影响日志换算，不改发生器电压）
%
% 通用参数：
%   --out data/my_run  保存目录（默认 <项目根>/data）
%   --study mouse01    实验编号，写进 raw.mat 与目录名
%   --cav 5            空化率 (%)，未给 --ncycle 时按占空比反算 BurstCount
%   --mb 15            上微泡后等待秒数
%
% 安全约定：电压单位一律是 mVpp；必填参数（频率/电压/PRF/时长）缺失或非法时
% 直接报错，绝不静默兜底成默认值，避免误开射频。无换能器/50 Ω 负载不要开输出。
%
% 参数也可写成 --freq=1.5 或 freq=1.5；大小写与下划线/连字符均可。

if nargin < 1
    print_help();
    return;
end

cmd = lower(strtrim(char(string(varargin{1}))));
args = varargin(2:end);
pcd_setup();          % 把 src/、rigol/、tests/ 加入 MATLAB 路径

switch cmd
    case 'help'
        print_help();
    case 'selftest'
        pcd_selftest_acquisition();
    case 'config'
        cli_config(args);
    case {'oneshot', 'run'}
        cli_acquire(cmd, args);
    otherwise
        error('pcd:cli:cmd', ...
            '未知子命令 "%s"。可用：selftest / config / oneshot / run / help。', cmd);
end
end

function print_help()
%PRINT_HELP 把函数上方的中文说明原样打印出来，方便 matlab -batch 里查用法。
h = help('pcd_cli');
fprintf('%s\n', h);
end

function cli_config(args)
%CLI_CONFIG 仪器地址的命令行配置：查看 / 自动扫描 / 打印配置文件路径。
if isempty(args)
    show = true;
else
    k = lower(strtrim(char(string(args{1}))));
    k = regexprep(k, '^--', '');
    show = strcmp(k, 'show');
end

if show
    disp(rigol_instr_config());
    fprintf('配置文件：%s\n', rigol_instr_config('file'));
    return;
end

if numel(args) == 1 && strcmp(k, 'auto')
    cfg = rigol_instr_config('autodetect');
    rigol_instr_config('save', cfg);
    fprintf('[PCD] 已保存仪器配置：%s\n', rigol_instr_config('file'));
    disp(cfg.detected);
    return;
end

if numel(args) == 1 && strcmp(k, 'file')
    fprintf('%s\n', rigol_instr_config('file'));
    return;
end
error('pcd:cli:config', 'config 只支持 --show / --auto / --file。');
end

function cli_acquire(cmd, args)
%CLI_ACQUIRE 解析参数 -> 生成适配层 -> 加锁 -> 调用算法层。
opt   = parse_args(args);
raw   = raw_from(opt);
ui    = make_adapter(raw);
lock  = cli_lock();                 %#ok<NASGU> % 变量必须留到函数结束，onCleanup 才会释放锁

if strcmp(cmd, 'oneshot')
    pcd_oneshot(ui);                % 单次采集，同样写 raw.mat + 分析图
else
    mode = 'feedback';
    if isfield(opt, 'mode')
        mode = char(string(opt.mode));
    end
    result = pcd_run_experiment(mode, ui);
    fprintf('[PCD] 完成：有效 %d 帧，目录 %s\n', result.n_pulse, result.file);
end
end

function opt = parse_args(args)
%PARSE_ARGS 把 --key value / --key=value / key=value 统一成结构体字段。
% 参数名做白名单映射：拼错立刻报错，而不是悄悄忽略后按默认值开射频。
opt = struct();
i = 1;
while i <= numel(args)
    tok = strtrim(char(string(args{i})));
    tok = regexprep(tok, '^--', '');
    tok = regexprep(tok, '^-', '');
    if isempty(tok)
        i = i + 1;
        continue;
    end
    eq = strfind(tok, '=');
    if ~isempty(eq)
        k = tok(1:eq(1)-1);
        v = tok(eq(1)+1:end);
        i = i + 1;
    else
        k = tok;
        if i == numel(args)
            error('pcd:cli:arg', '参数 %s 缺少取值。', k);
        end
        v = char(string(args{i+1}));
        i = i + 2;
    end
    k = lower(strrep(strtrim(k), '-', '_'));
    opt.(canon_key(k)) = v;
end
end

function k = canon_key(k)
%CANON_KEY 别名 -> pcd_fus_params / 适配层认识的字段名。
switch k
    case {'mode'},                         k = 'mode';
    case {'out','dir','outdir','directory'}, k = 'directory';
    case {'study','studyid'},              k = 'studyID';
    case {'freq','f','freqmhz'},           k = 'freq_mhz';
    case {'volt','v','voltmvpp'},          k = 'volt_mVpp';
    case {'prf','prfhz'},                  k = 'prf_hz';
    case {'duration'},                     k = 'duration_s';
    case {'ncycle','ncycles'},             k = 'n_cycle';
    case {'cav','cavpct'},                 k = 'cav_pct';
    case {'npts'},                         k = 'npts';
    case {'target','targetdb'},            k = 'target_db';
    case {'iclimit','iclimitdb'},          k = 'ic_limit_db';
    case {'max','maxmvpp'},                k = 'max_mVpp';
    case {'base','basemvpp'},              k = 'base_mVpp';
    case {'step','vstepmvpp'},             k = 'vstep_mVpp';
    case {'gain','ampgain'},               k = 'amp_gain';
    case {'mb','mbloads'},                 k = 'mb_load_s';
    case {'ctrl','ctrlmetric'},            k = 'ctrl_metric';
    case {'dbgfreq'},                      k = 'dbg_freq';
    case {'dbgvolt'},                      k = 'dbg_volt';
    otherwise
        error('pcd:cli:arg', ...
            '未知参数 --%s。请查 pcd_cli 的帮助（直接运行 pcd_cli）。', k);
end
end

function raw = raw_from(opt)
%RAW_FROM 把字符串参数转成数值/字符串字段，交给 pcd_fus_params 统一校验。
raw = struct();
numKeys = {'freq_mhz','volt_mVpp','prf_hz','duration_s','n_cycle','cav_pct', ...
    'npts','target_db','ic_limit_db','max_mVpp','base_mVpp','vstep_mVpp', ...
    'amp_gain','mb_load_s','dbg_freq','dbg_volt'};
for ii = 1:numel(numKeys)
    k = numKeys{ii};
    if ~isfield(opt, k)
        continue;
    end
    x = str2double(opt.(k));
    if ~isscalar(x) || ~isfinite(x)
        error('pcd:cli:arg', '参数 %s 需要有限数字，收到 "%s"。', k, opt.(k));
    end
    raw.(k) = x;
end

strKeys = {'directory','studyID','ctrl_metric'};
for ii = 1:numel(strKeys)
    k = strKeys{ii};
    if isfield(opt, k)
        raw.(k) = char(string(opt.(k)));
    end
end

% 单次采集的频/压：优先用 --dbgfreq/--dbgvolt，没给就沿用正式实验参数。
% 缺失时保留 NaN，由 pcd_oneshot 明确报错，不在这里兜底。
if ~isfield(raw, 'dbg_freq') && isfield(raw, 'freq_mhz')
    raw.dbg_freq = raw.freq_mhz;
end
if ~isfield(raw, 'dbg_volt') && isfield(raw, 'volt_mVpp')
    raw.dbg_volt = raw.volt_mVpp;
end
end

function ui = make_adapter(raw)
%MAKE_ADAPTER 无界面适配层：状态打到终端，波形/实时曲线不做前端显示。
% 注意所有采集数据仍由算法层完整写入 raw.mat 与 PNG，只是不推给网页。
ui = struct( ...
    'params',     @() pcd_fus_params(raw), ...
    'raw',        @() raw, ...
    'debugfv',    @() cli_debugfv(raw), ...
    'outdir',     @() cli_outdir(raw), ...
    'waveform',   @(varargin) [], ...
    'trend',      @(varargin) [], ...
    'clearTrend', @() [], ...
    'status',     @(s) fprintf('[PCD] %s\n', char(string(s))), ...
    'countdown',  @(varargin) []);
end

function [f, v] = cli_debugfv(raw)
%CLI_DEBUGFV 读取单次采集的频/压；非法值返回 NaN，由调用方拒绝执行。
f = num_or_nan(raw, 'dbg_freq');
v = num_or_nan(raw, 'dbg_volt');
if isnan(f), f = num_or_nan(raw, 'freq_mhz'); end
if isnan(v), v = num_or_nan(raw, 'volt_mVpp'); end
end

function v = num_or_nan(S, k)
v = NaN;
if isstruct(S) && isfield(S, k)
    x = S.(k);
    if isnumeric(x) && isscalar(x) && isfinite(x)
        v = double(x);
    end
end
end

function d = cli_outdir(raw)
%CLI_OUTDIR 确保保存目录存在，返回给算法层。默认放项目根/data。
d = fullfile(pcd_root(), 'data');
if isfield(raw, 'directory') && ~isempty(raw.directory)
    d = char(string(raw.directory));
end
if ~isfolder(d)
    [ok, msg] = mkdir(d);
    if ~ok
        error('pcd:cli:outdir', '无法创建保存目录 %s：%s', d, msg);
    end
end
end

function lock = cli_lock()
%CLI_LOCK 抢占 pcd_visa 运行锁，防止两个进程同时操作同一台仪器。
% pcd_visa 通过 isvalid(主人对象) 判断会话是否还活着；这里用 containers.Map
% （handle 对象）当主人，而不是 figure —— 这样 matlab -batch 无图形也能跑。
% 返回的 onCleanup 在异常 / Ctrl-C 时自动关射频并释放锁。
[ok, token] = pcd_visa('try_busy', containers.Map());
if ~ok
    error('pcd:cli:busy', '已有采集会话占用仪器；等它结束或重启 MATLAB 后重试。');
end
global pcd_abort %#ok<GVMIS>
pcd_abort = false;
lock = onCleanup(@() pcd_visa('end_busy', token));
end
