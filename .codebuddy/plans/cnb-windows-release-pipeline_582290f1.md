---
name: cnb-windows-release-pipeline
overview: 把 .github/workflows/cd.yml 里的 Windows 发版能力改写成 CNB 流水线配置文件，放在 .cnb/workflows/ 下（配合仓库根 .cnb.yml 的 include 与 .cnb/web_trigger.yml 按钮），在 Linux amd64 节点上用 mingw 交叉编译出 pip 形态的 icode.exe，打包后创建/更新 CNB Release 并上传附件。
todos:
  - id: create-root-and-button
    content: 新建 .cnb.yml（include 子目录流水线）与 .cnb/web_trigger.yml（TAG 输入按钮）
    status: completed
  - id: pipeline-skeleton
    content: 编写 .cnb/workflows/cd-windows.yml 骨架：runner、env、镜像、stage 划分
    status: completed
    dependencies:
      - create-root-and-button
  - id: toolchain-and-wheel
    content: 实现工具链 stage 与 wheel stage（fetch_rg、uv build、TAG 版本一致性校验）
    status: completed
    dependencies:
      - pipeline-skeleton
  - id: pyapp-patch-and-crossbuild
    content: 新建 scripts/cnb/patch_pyapp.sh 并实现 PyApp 下载、补丁断言与 mingw 交叉编译
    status: completed
    dependencies:
      - toolchain-and-wheel
  - id: package-and-checksum
    content: 实现 icode.exe 打包 zip、SHA256SUMS 与 PE32+ 静态校验
    status: completed
    dependencies:
      - pyapp-patch-and-crossbuild
  - id: release-and-upload
    content: 接入 git:release 与 cnbcool/attachments 上传 Release 附件
    status: completed
    dependencies:
      - package-and-checksum
  - id: verify-with-docs
    content: Use [skill:cnb-pipeline] 与 [skill:cnb-docs] 对照官方文档核对配置并输出首次跑通排查清单
    status: completed
    dependencies:
      - release-and-upload
---

## 用户需求

把现有 GitHub Actions 发布脚本 `.github/workflows/cd.yml` 改写成 **CNB（云原生构建）流水线**，配置存放在 `.cnb/workflows/` 目录，只保留 **Windows 版本** 的编译，并把产物 **上传到 CNB Release**。

## 核心功能

- **手动触发**：CNB 仓库分支详情页出现「构建 Windows 包并发布」按钮，弹窗填写版本标签（如 `v0.38.0`），点击即执行；不做 `tag_push` 自动触发。
- **编译 Windows 版**：在没有 Windows 构建机的前提下，改在 Linux amd64 节点上使用 mingw 交叉编译，产出 **pip 形态** 的 `icode.exe`（首次运行时从 PyPI 安装依赖，与现有 offline 形态不同）。
- **版本一致性校验**：填写的标签去掉 `v` 后必须等于 wheel 的版本号，不一致立即失败，避免发布错版本。
- **打包与校验和**：把 `icode.exe` 打成 zip，附 `SHA256SUMS.txt`，并做静态校验（确认是 Windows PE 可执行文件、压缩包内容正确）。
- **发布到 Release**：按填写的标签创建（或重建）CNB Release，并把 zip 与校验和作为附件上传，可在页面直接下载。

## 说明

- 只做 x86_64 一个目标；不做 PyPI 发布、不做其他平台二进制、不做安装脚本回归校验、不做 CI 测试前置。
- 保留原 `.github/workflows/cd.yml` 不删不改，GitHub 侧发版能力不受影响。
- 每次重复触发同一标签会重建同名 Release（旧的附件被替换），需在配置注释中写明。


## Tech Stack
- 平台：CNB 云原生构建（`.cnb.yml` + `.cnb/workflows/` + `.cnb/web_trigger.yml`）
- 节点：官方 Linux 节点 `cnb:arch:amd64`（Windows 无官方节点，故交叉编译）
- 镜像：`rust:1.90.0-bookworm`（pinned tag），apt 安装 `mingw-w64 zip unzip jq`
- 工具：`uv==0.13.7`（pip 安装，与 cd.yml 的 setup-uv 版本一致）、CPython 由 `.python-version`（3.14.10）经 uv 下载
- 交叉编译目标：`x86_64-pc-windows-gnu`（PyApp 0.29.0，pip 形态）

## 关键设计决策

1. **配置落位**：CNB 只读仓库根的 `.cnb.yml`，因此根文件只写 `include: [.cnb/workflows/cd-windows.yml]`，真正的流水线放在用户指定的 `.cnb/workflows/` 下（官方 include 支持相对仓库根的本地路径）。另加 `.cnb/web_trigger.yml` 声明按钮与 `TAG` 输入项。
2. **单条 pipeline**：`runner` 只能配在 pipeline 级，且各 stage 顺序执行、共享同一工作目录，所以整个“编译→打包→发布”放在一条 pipeline 的多个 stage 里；插件任务（`git:release`、`cnbcool/attachments`）以独立容器启动，官方 Linux 节点具备 Docker 能力，可直接使用。
3. **形态选择**：用户已确认放弃 Windows 自托管机，改交叉编译，只能产出 pip 形态（`PYAPP_DISTRIBUTION_SOURCE` 指向 Windows CPython 发行包，`PYAPP_DISTRIBUTION_EMBED=true`、`PYAPP_PROJECT_PATH=<wheel>`、`PYAPP_PIP_ALLOW_CONFIG=true`、`PYAPP_DISTRIBUTION_PIP_AVAILABLE=true`、`PYAPP_FULL_ISOLATION=true`），与 `scripts/build.ps1` 默认分支一致；离线形态所需的 `build_offline_dist.sh` 全程不调用（它需要在目标平台上运行 Windows 解释器）。
4. **PyApp 补丁保留**：`src/process.rs` 的非 UTF-8 容错、`src/app.rs`/`src/distribution.rs` 的 `chrys-runtime.exe` 别名逻辑迁移为独立的 `scripts/cnb/patch_pyapp.sh`（或 stage 内联），并保留原 cd.yml 的 grep 断言，失败即中止。
5. **发布链路**：`git:release`（先创建/重建 Release，`overlying: false`，`tag: $TAG`）→ `cnbcool/attachments`（`tag: $TAG`，`attachments: ./release/*`）严格串行；由于无法在 Linux 上运行 exe，用 `file`/`objdump` 校验 PE32+ 与压缩包内容替代冒烟测试。

```mermaid
flowchart LR
    A[web_trigger 按钮<br/>输入 TAG] --> B[准备工具链<br/>mingw/uv/rust target]
    B --> C[fetch_rg --all<br/>uv build --wheel<br/>TAG 与版本一致性校验]
    C --> D[下载 PyApp 源码<br/>三处补丁 + grep 断言]
    D --> E[cargo build<br/>x86_64-pc-windows-gnu<br/>pip 形态 PYAPP_*]
    E --> F[icode.exe → zip<br/>SHA256SUMS + PE 校验]
    F --> G[git:release<br/>创建/重建 Release]
    G --> H[cnbcool/attachments<br/>上传 zip 与校验和]
```

## Implementation Notes

- **变量传递**：web_trigger 的 `inputs` 对象键即环境变量名；`TAG` 需在 `settings`/`options` 中做变量替换才传给插件，若某字段不支持替换，改用 `optionsFrom` 指向 stage 内脚本生成的参数文件；不要依赖 `env` 传给插件任务（官方明确不传自定义 env）。
- **版本校验**：`TAG` 去 `v` 必须等于 `dist/icode_tui-<ver>-py3-none-any.whl` 的版本，否则退出非 0（沿用 cd.yml:66-84 的语义），杜绝“标签与 wheel 版本不一致”。
- **交叉编译环境**：显式 `mv wheel.whl` 进 PyApp 目录并令 `PYAPP_PROJECT_PATH=<文件名>`；`rustup target add x86_64-pc-windows-gnu` 后在含 `Cargo.toml` 的目录执行 `cargo build --release --target x86_64-pc-windows-gnu`；链接器由 `cc` crate 自动解析（必要时显式 `CARGO_TARGET_X86_64_PC_WINDOWS_GNU_LINKER=x86_64-w64-mingw32-gcc`）。
- **PyApp 补丁必须断言**：三处 perl 替换后逐条 grep（`CHRYS_RUNTIME_EXE`、`target_os = "macos"`、`target_os = "linux"`、`ensure_runtime_aliases`、`runtime_python_path`、`source_pth_path`、`fs::hard_link`、`python_command(&app::runtime_python_path())`），任一缺失即失败——否则编出的 runtime 与 chrys 启动逻辑不匹配。
- **性能**：wheel 构建与 cargo 编译是主要耗时；stage 串行已够用，`runner.cpus` 提到 8~16 缩短编译；不要把 `dist/`、`target/` 放到节点缓存里（跨节点不可靠）。
- **安全/影响面**：只新增 3 个 CI 配置文件 + 1 个补丁脚本，不改 Python 源码、不改 `.github/workflows/cd.yml`；Release 只含 Windows zip 与校验和；`git:release` 默认“先删除再重建”，重复触发同一标签会替换旧附件，需在 YAML 注释中显式说明。
- **日志**：apt/uv/cargo 输出保留，但用 `--quiet` 压缩 uv；不打印任何 token（CNB 自动注入的 `CNB_TOKEN` 只由插件消费）。

## 目录结构

```
/workspace/
├── .cnb.yml                                # [NEW] CNB 入口，仅 include 子目录里的流水线定义
├── .cnb/
│   ├── web_trigger.yml                     # [NEW] 分支详情页按钮：TAG 输入（required，默认 v0.38.0）+ 权限说明
│   └── workflows/
│       └── cd-windows.yml                  # [NEW] 主流水线：web_trigger 事件，amd64 节点，7 个 stage
├── scripts/
│   └── cnb/
│       └── patch_pyapp.sh                  # [NEW] PyApp 源码三处补丁 + grep 断言（从 cd.yml:195-232 迁移）
```

**`.cnb/workflows/cd-windows.yml`**（主文件，结构骨架）：
```yaml
"**":
  web_trigger_build_windows:
    - runner:
        tags: cnb:arch:amd64
        cpus: 8
      env:
        PYAPP_VERSION: "0.29.0"
        PYTHON_BUILD_STANDALONE_RELEASE: "20261026"
        WINDOWS_TRIPLE: x86_64-pc-windows-msvc
      docker:
        image: rust:1.90.0-bookworm
      stages:
        - name: toolchain        # apt: mingw-w64 zip unzip jq；rustup target add；uv==0.13.7
        - name: wheel            # fetch_rg --all → uv build --wheel → TAG/版本一致 → check_wheel
        - name: pyapp            # 下载 source.tar.gz → 打补丁脚本 → 断言
        - name: cross-build      # pip 形态 PYAPP_* → cargo build --target x86_64-pc-windows-gnu
        - name: package          # icode.exe → zip → SHA256SUMS → file/objdump 校验 PE32+
        - name: release          # type: git:release, options.tag: $TAG
        - name: attach           # image: cnbcool/attachments:latest, settings.tag: $TAG
```
各 stage 详细要求：`wheel` 必须从 `.python-version` 推导 `PYAPP_PYTHON_VERSION=3.14`（去补丁号）并拼出 Windows CPython 发行包 URL（`cpython-3.14.10+20261026-x86_64-pc-windows-msvc-install_only_stripped.tar.gz`）；`package` 产物名 `icode-windows-x86_64-v<ver>-pip.zip`，校验和写入 `release/SHA256SUMS.txt`；`release`/`attach` 的 `tag` 均取 `$TAG`，顺序不可调换（附件要求 Release 已存在）。

**`.cnb/web_trigger.yml`**：`branch: [{ buttons: [{ name: 构建 Windows 包并发布, event: web_trigger_build_windows, description: 交叉编译 Windows 版 icode.exe 并发布到 Release, inputs: { TAG: { name: 版本标签, required: true, default: v0.38.0, placeholder: v0.38.0 } } }] }]`。

**`.cnb.yml`**：`include: [.cnb/workflows/cd-windows.yml]`（+ 注释说明 CNB 只读根配置、不支持直接引用子目录作为主配置）。


## Agent Extensions
### Skill
- **cnb-pipeline**
  - Purpose: 按 CNB 官方规范编写并逐项核对 `.cnb.yml`、`.cnb/web_trigger.yml` 的字段、事件适用性、插件参数与变量替换规则
  - Expected outcome: 生成的三个配置通过“结构 / 事件 / 变量 / 插件参数 / 骨架”五项目档核对，并产出首次跑通排查清单
- **cnb-docs**
  - Purpose: 落笔前现查 `grammar.md`（include、options、runner）、`git/release`、`cnbcool/attachments`、`web-trigger` 的最新原文
  - Expected outcome: 关键字段与参数以官方文档原文为据，避免凭记忆写错参数名
