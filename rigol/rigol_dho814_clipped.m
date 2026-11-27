function [tf, lvl] = rigol_dho814_clipped(x, scale_vdiv)
%RIGOL_DHO814_CLIPPED 判断一帧采样是否已被示波器竖直量程削顶。
%
%   [tf, lvl] = rigol_dho814_clipped(x, scale_vdiv)
%
% 贴轨帧必须丢弃、不得写入 SC/电压。以前 98% 满量程才判，软削顶（平顶但峰值
% 略低于标称满格）仍会进 SC，偶次谐波被压、奇次假峰。现改为：
%   1) 峰值 ≥ 满量程 90%
%   2) 或峰值 ≥ 85% 且大量点堆在峰值附近（平顶）
cfg = rigol_instr_config();
lvl = (cfg.scope_vdiv / 2) * scale_vdiv;
tf = false;
if isempty(x) || ~(isfinite(lvl) && lvl > 0)
    return
end
x = x(:);
pk = max(abs(x));
if ~(isfinite(pk) && pk > 0)
    return
end
if pk >= 0.90 * lvl
    tf = true;
    return
end
if pk >= 0.85 * lvl
    % 平顶检测：只看「贴近峰值的一整段是否几乎恒定」。
    % 旧写法只数点数，1.5 MHz 正弦在 31.25 MSa/s 下每周期都有约 13% 的采样点
    % 落在 0.98×峰值以上，192 个周期累计几百个点，于是 87.5% 满格的正常正弦
    % 被误判成削顶、整帧丢弃（自检里 7.0 mV / 8 mV 满格这一项就会失败）。
    % 真削顶是运放/ADC 被钉在rail上，平台内幅度几乎不变；分别看正负两侧。
    need = max(30, 0.0005 * numel(x));
    for sgn = [1 -1]
        vals = x(sgn * x >= 0.98 * pk);
        if numel(vals) >= need && (max(vals) - min(vals)) <= 0.005 * pk
            tf = true;
            return
        end
    end
end
end
