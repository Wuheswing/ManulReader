# 墨架安装包

每次交付 IPA 时，下载本次 GitHub Actions 的 MochiShelf-iOS 压缩包到临时目录，使用本次构建提供的 SHA-256 摘要运行 `Tools/Install-Ipa.ps1 -Archive <zip路径> -Digest <摘要>`。脚本校验成功后自动覆盖项目根目录的 `MochiShelf.ipa`。交付时链接这个固定路径，不再另存带版本号的 IPA。下载或校验失败时保留上次的安装包。
