function root = pcd_root()
%PCD_ROOT 返回本项目的可写工作根目录。
%
% 优先取环境变量 PCD_HOME（兼容旧名 PFC_HOME），便于边缘设备把配置和数据
% 指到固定磁盘；未设置时返回本文件所在目录（项目根）。
%
% 仪器配置（rigol_config.ini）与默认数据目录（data/）都放在该目录下。
% 保留旧目录迁移逻辑，是为了让已有实验室机器的配置不丢失。
persistent cached
if ~isempty(cached)
    root = cached;
    return;
end

envHome = strtrim(getenv('PCD_HOME'));
if isempty(envHome)
    envHome = strtrim(getenv('PFC_HOME'));
end
if ~isempty(envHome)
    root = envHome;
elseif isdeployed
    if ispc && ~isempty(getenv('LOCALAPPDATA'))
        root = migrated_dir(fullfile(getenv('LOCALAPPDATA'), 'PCD'), ...
            fullfile(getenv('LOCALAPPDATA'), 'PFC'));
    elseif ~isempty(getenv('HOME'))
        root = migrated_dir(fullfile(getenv('HOME'), '.pcd'), ...
            fullfile(getenv('HOME'), '.pfc'));
    else
        root = migrated_dir(fullfile(tempdir, 'PCD'), fullfile(tempdir, 'PFC'));
    end
else
    root = fileparts(mfilename('fullpath'));
    if isempty(root)
        root = pwd;
    end
end

if ~isfolder(root)
    try
        mkdir(root);
    catch
    end
end
cached = root;
end

function d = migrated_dir(newDir, oldDir)
% 对外目录改叫 PCD 后，如果机器上还只有旧的 PFC 数据，先沿用，避免参数/存档丢了。
if isfolder(oldDir) && ~isfolder(newDir)
    d = oldDir;
else
    d = newDir;
end
end
