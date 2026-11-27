function root = pcd_setup()
%PCD_SETUP 把项目所有子目录加入 MATLAB 搜索路径。
%
%   root = pcd_setup();
%
% 目录结构（无前端，只有后端与命令行入口）：
%   src/core  参数校验、采集/闭环流程、信号处理、存盘与作图
%   src/io    仪器会话、VISA 锁、通道标签、接线说明
%   rigol     RIGOL DHO814 / DG2052 驱动
%   tests     不接仪器的采集链自检
%
% pcd_cli 每次启动都会调用本函数；从 MATLAB 直接调算法函数时，
% 先在新会话里跑一次 pcd_setup 即可。
root = fileparts(mfilename('fullpath'));
if isempty(root)
    root = pwd;
end
addpath(genpath(root));
end
