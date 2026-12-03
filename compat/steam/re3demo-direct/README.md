# 生化危机 3 浣熊市试玩版 · Pro S 直通配置

适用于旧柚 Pro 2.1.8 的 Steam 子进程直通候选版、Pro S（Maleoon 935）和 Steam AppID `1173690`。候选版包含提交 `612031ab4780ccf1463f90fe0214282da1d722c3`。实测 Pro S 签名 HAP 的 SHA-256 为 `9c786eb3a9a979a70ab32da3fc52ed87ca0d858566651a5803f19ffd6d7f4cfa`。

在 Pro S 上按下列步骤配置一次后，后续可直接点击原 Steam 封面。已验证两次冷启动均能走到站台。普通 HAP 安装流程目前还需要配套部署这个 ZIP。

## 安装

1. 将 ZIP 中的 `compat-profiles` 文件夹解压到设备的 `Download/com.vintage.pomelopro/`，使 Wine 能访问 `Z:\compat-profiles\re3demo-direct\launch.cmd`。
2. 打开 Steam 中这款试玩版的「属性 → 通用 → 启动选项」，填入下方命令。如果已有自定义命令，请先记下原值以便恢复。

   ```text
   C:\windows\system32\cmd.exe /d /c Z:\compat-profiles\re3demo-direct\launch.cmd %command%
   ```

3. 在旧柚 Pro 的原 Steam 游戏封面设置中选 `VirGL`。该候选版在这个选项下为 D3D11 选择支持系统 Vulkan 的 Legacy DXVK。实测使用虚拟桌面、游戏模式，画面插帧选「关闭」。从封面启动游戏，在「选项 → 图形」中使用 DirectX 11、1280×800、图像质量 50%。

本配置使用修改过的 x64 DXVK 1.10.3。`dxvk.conf` 关闭这个游戏的 DXBC 浮点控制，避免切入图形选项时卡死。运行库将每个 draw 或 dispatch 单独提交，避免先前在开场剧情出现的设备丢失。启动脚本为 `re3demo.exe` 设置两个 Wine DLL 加载规则，以阻止 Steam 的 64 位覆盖层在剧情阶段载入；已有同名自定义规则优先。

## 生成兼容包

使用验证过的 AMD64 DLL 生成兼容包。脚本逐个检查 SHA-256 和 PE 架构，并在发布 ZIP 前核对包内成员。

```sh
python compat/steam/re3demo-direct/package.py --d3d11 path/to/d3d11.dll --dxgi path/to/dxgi.dll --output RE3-Demo-ProS-Direct.zip
```

## 恢复

先恢复该游戏原有的 Steam 启动选项，再还原封面的图形设置。需要恢复覆盖层时，在对应 Wine 容器的注册表中打开 `HKCU\Software\Wine\AppDefaults\re3demo.exe\DllOverrides`，只删除由本配置新增的空值 `gameoverlayrenderer64` 和 `*gameoverlayrenderer64`。
