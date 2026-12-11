# CarCanvas iOS 16 — experimental read-only port

This is an independent, **unvalidated** source adaptation of [LinkPass888/CarCanvas](https://github.com/LinkPass888/CarCanvas), based on tag `v2.0.2`, source commit `a8677d39993be7efb2323e0a56897dc55aae22a3`. It is not an upstream release and has no upstream endorsement. Original copyrights, GPL licence and vendored notices remain intact. The unchanged upstream READMEs below describe the original newer-system backend, not iOS 16 support.

This standalone repository publishes a self-contained snapshot of the documented source commit; it does not include or rewrite the upstream Git history.

## Scope

The original v2.0.2 release targets iOS 26 and has a strong dependency on `libswift_DarwinFoundation1.dylib`. Changing Info.plist or re-signing does not fix that dependency. This experiment rebuilds from source with an iOS 16 deployment target and an Xcode 16.4 / iOS 18.5 SDK toolchain; its output must pass a separate dependency/minimum-OS audit. Building with that SDK alone is **not** a guarantee of iOS 16 launch or ABI compatibility.

- Independent bundle identifier: `com.carcanvas.ios16`; display name: `CarCanvas 16 Test`.
- Opt-in `CARCANVAS_IOS16_TROLLSTORE` flag; the original `project.yml` remains unchanged.
- Runtime experimental route is limited to major version 16 and requires the actual signature entitlement `com.apple.private.security.no-sandbox = true`. Intended for TrollStore testing; enterprise/AltStore signing is not an equivalent route. An entitlement is not proof of successful file access.
- Direct candidate listing is restricted to the existing Application-container whitelist, with exact `com.apple.CarPlayWallpaper` identity and stable directory inode checks. No arbitrary user path input, worse_query token request, App Group symlink swap or inode scanner is used by this route.
- This first stage is **read-only with respect to the system CarPlay wallpaper cache**. Apply, restore, cache deletion and NeoSpring interface reload are rejected. The app may still write its own preferences, staged edits, previews and logs in its own container.
- Newer UI APIs have compatible alternatives. No cache-writing feature has been declared tested or enabled merely to make the UI look functional.

## Building

On macOS with Xcode 16.4 selected, XcodeGen and Python 3:

```sh
bash scripts/build-ios16-diagnostic.sh
```

The dedicated `.github/workflows/ios16-diagnostic.yml` workflow runs on push **only to `port/ios16-trollstore-experimental`**, and also permits explicit manual dispatch. This branch-scoped push trigger bootstraps workflow registration in this new repository; it does not enable builds on upstream or other branches. The original upstream workflow is retained; do not push `main` or `v*` tags if you only intend a diagnostic build.

The build script runs source checks, compiles, injects localizations, ad-hoc signs the app, verifies that signature, and audits all detected Mach-O images before packaging. The diagnostic IPA and audit are published only if the structural gate passes. No personal certificate, provisioning profile or signing secret is required. TrollStore and device trust remain separate from this ad-hoc signature check.

```sh
python3 scripts/verify-repository.py
python3 scripts/verify-ios16-port.py
python3 scripts/audit-ios16-app.py --app path/to/CarCanvas.app
```

The first two commands are repository/source and synthetic-parser checks, **not Swift runtime tests**. The binary audit rejects too-new minimum versions, unsupported image formats, unresolved bundled strong dependencies and the known missing Swift library; it is deliberately not a full catalogue of iOS 16 system symbols.

## Required device validation

No device launch, sandbox grant, cache read, write, restore or reload success is implied. First validate cold launch and retrieve logs, then exact container discovery and cache preview on iOS 16. Test photo selection/crop and cancellation, local history/export and both supported/unsupported experimental OS states. Do not enable system writes until an independently reviewed write/rollback design and device read-access evidence are available. Back up data before installing experimental software.

## 中文说明

这是独立的 iOS 16 实验移植，不是上游正式版本。首阶段只验证启动、容器识别与缓存读取，**不支持实际替换/还原/删除 CarPlay 系统壁纸，也不执行界面重载**。本机静态检查、云编译成功、签名校验或界面能显示都不代表真机权限与功能已经验证。需通过 TrollStore 保留必要权限后另行进行真机验证；普通证书重签不是同等条件。
