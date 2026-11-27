function ui = pcd_adapter_check(ui)
%PCD_ADAPTER_CHECK 校验算法层收到的「输出适配层」是否具备约定接口，并原样返回。
%
% 本项目没有图形界面。算法层只通过下面这组函数句柄输出信息：
% 命令行实现见 pcd_cli（状态打到终端，波形/曲线为空操作，数据照常落盘）。
% 保留这一层是为了让采集/闭环算法不关心输出方式：以后换成日志服务或
% 别的宿主时，只要提供下面这些函数句柄，算法层一行都不用改。
%
%   ui.params()                             读 FUS 参数（已校验）
%   ui.raw()                                读原始参数字典
%   [f, v] = ui.debugfv()                   采集频率 / 电压（非法时为 NaN）
%   ui.outdir()                             本次保存目录
%   ui.waveform(y, fs, f0, name, opts)      时域/频谱输出；opts.ch='tx'|'pcd'
%                                           分流两路（第 5 个参数可省略）
%   ui.trend(k, sc, ic, volt, xmax, ymax)   追加一组实时点
%   ui.clearTrend()                         清空实时曲线
%   ui.status(s)                            输出一行状态
%   ui.countdown(remain_s, total_s)         墙钟倒计时（NaN 则关掉）
%
% 调用方：pcd_run_experiment / pcd_oneshot。
need = {'params', 'raw', 'debugfv', 'outdir', ...
    'waveform', 'trend', 'clearTrend', 'status', 'countdown'};

bad = '';
if ~isstruct(ui)
    bad = '不是结构体';
else
    for i = 1:numel(need)
        k = need{i};
        if ~isfield(ui, k)
            bad = sprintf('缺少 %s', k);
            break;
        elseif ~isa(ui.(k), 'function_handle')
            bad = sprintf('%s 不是函数句柄', k);
            break;
        end
    end
end
if ~isempty(bad)
    error('PCD:adapter', ...
        ['输出适配层不符合约定（%s）。\n需要：%s\n' ...
         '命令行实现见 pcd_cli。'], ...
        bad, strjoin(need, ' / '));
end
end
