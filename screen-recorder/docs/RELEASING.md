# 发布

1. 更新 `Resources/Info.plist` 的版本号与构建号，以及 CHANGELOG.md。
2. 运行 `./Scripts/test.sh` 和 `./build.sh`，按 TESTING.md 做真实设备验收。
3. 默认包按当前构建机器架构命名；没有对应架构的实测不要宣称支持已验证。
4. 在 GitHub 创建公开仓库，将本目录作为仓库根目录推送。不要上传外层原工作目录。
5. 在 GitHub Releases 创建对应版本，上传 `dist/` 下的 DMG、ZIP 与 SHA-256 校验文件，写明签名/公证状态和已知限制。

CI 的 Build 工作流在 push、PR 或手动触发时运行测试与打包并上传构建产物。下载 CI 产物不是已发布 Release。

## 首次推送示例

以下地址为建议仓库名，创建后才能推送：

```bash
git remote add origin https://github.com/zhou-10086/screen-recorder.git
git push -u origin main
```

若已有 origin，先用 `git remote -v` 核对后再调整，不要覆盖其他项目。

## 签名与隐私

开源构建不包含个人证书、私钥、钥匙串或固定密码。默认使用临时签名；如要稳定的发布签名、公证与分发，请自行配置 Apple 开发者签名流程。不要在 README 中保证更新后系统权限一定保留。

录屏样本、用户桌面截图、对话全文、日志和绝对本机路径均不应作为公开演示素材。需要界面演示时用虚构数据重新录制。
