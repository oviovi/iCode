---
name: cnb-linux-release-pipeline
overview: 在现有 CNB Windows 发版流水线基础上加上 Linux x86_64（offline 形态）交叉/原生构建：把 .cnb/workflows/cd-windows.yml 改名为 .cnb/workflows/cd.yml，事件改为 web_trigger_build_release，一条 amd64 流水线内依次构建 Linux offline 包（含离线冒烟测试与 glibc 2.17 校验）和 Windows pip 包，最后统一创建 Release 并上传全部产物。
todos:
  - id: rename-pipeline-and-button
    content: 重命名流水线为 .cnb/workflows/cd.yml，事件改 web_trigger_build_release，并同步 .cnb.yml 与 .cnb/web_trigger.yml
    status: completed
  - id: add-linux-stage
    content: 新增 build-linux-x86_64 stage：musl launcher + gnu offline 发行版、glibc 2.17 校验、关网冒烟与 tar.gz 打包
    status: completed
    dependencies:
      - rename-pipeline-and-button
  - id: rework-windows-stage
    content: 改造 build-windows-x86_64 stage：复用 dist 的 wheel、子 shell 隔离 PYAPP_*、保留 PE32+ 校验与 zip
    status: completed
    dependencies:
      - rename-pipeline-and-button
  - id: checksums-and-attachments
    content: 新增 checksums stage，并把 Release 附件扩展为 tar.gz、zip 与 SHA256SUMS
    status: completed
    dependencies:
      - add-linux-stage
      - rework-windows-stage
  - id: sync-guard-and-verify
    content: 同步 test_python_pin.py 守卫键名，用 [skill:cnb-pipeline] 与 [skill:cnb-docs] 核对配置，并跑 YAML/bash/ruff/pytest/Smart Test 验证
    status: completed
    dependencies:
      - checksums-and-attachments
---


## 用户需求
在已落地的 CNB Windows 发版流水线基础上，**增加 Linux 编译支持**，并保持「一次点击产出多平台包并发布到 CNB Release」的体验。

## 需求澄清结论（已确认）
- **架构范围**：Linux 只做 **x86_64**，在官方 `cnb:arch:amd64` 节点上原生构建；不做 aarch64。
- **产物形态**：Linux 用 **offline 形态**（内置全部依赖、首次运行不联网），与 GitHub CD 的 linux 腿一致，包含离线冒烟测试与 glibc 2.17 底线校验。
- **接入方式**：合并为**一个按钮 / 一条流水线**——配置文件由 `.cnb/workflows/cd-windows.yml` 改为 `.cnb/workflows/cd.yml`，事件名改为 `web_trigger_build_release`；一次点击同时产出 Windows（交叉编译）与 Linux x86_64（原生）两个包，建一个 Release 并上传全部产物。

## 核心功能
- **单一手动按钮**：分支详情页「构建并发布 Windows + Linux 包」，弹窗填写版本标签（如 `v0.38.0`），必填、无默认值。
- **版本一致性校验**：标签去掉 `v` 必须等于 wheel 版本，不匹配立即失败。
- **Linux 包**：musl 静态 launcher + 内嵌 gnu CPython 3.14.10 离线发行版，产物 `icode-linux-x86_64-v<ver>-offline.tar.gz`（内含可执行文件 `icode`），并执行关闭网络的冒烟测试（冷启/热启 `--version`、`serve --help`、`acp --help`）与 glibc 2.17 底线校验。
- **Windows 包**：保持现有 pip 形态交叉编译，产物 `icode-windows-x86_64-v<ver>-pip.zip`，复用同一份 wheel。
- **发布**：先按标签创建（或同标签重建）Release，再上传两个平台包与 `SHA256SUMS.txt`。

## 说明
- 不改动 `.github/workflows/*`、不改 Python 源码；重复触发同一标签仍会重建同名 Release 并替换旧附件。
- 两个平台的构建互不影响：Linux 走 offline 环境变量、Windows 走 pip 环境变量，需彼此隔离。



## 技术栈与平台约束
- 平台：CNB 云原生构建；配置入口为仓库根 `.cnb.yml`（`include` 指向 `.cnb/workflows/cd.yml`），按钮声明在 `.cnb/web_trigger.yml`。
- 节点：`cnb:arch:amd64`，`runner.cpus: 8`；`runner` 只能配在 pipeline 级，因此 Linux 与 Windows 构建必须放在**同一条 pipeline 的不同 stage**（无法分派到不同节点）。
- 镜像：`rust:1.90.0-bookworm`（已确认 Docker Hub 上存在）；apt 按 stage 安装所需包。
- 工具：`uv 0.13.7`（与 cd.yml 的 setup-uv 版本一致，`astral.sh/uv/0.13.7/install.sh` 已确认可达）。
- PyApp `0.29.0`（`source.tar.gz` 已确认可达）。

## 关键实现决策
1. **stage 是独立容器、只有工作区卷共享**：apt/rustup/uv 的安装状态不跨 stage，因此每个构建 stage 只安装自己需要的包；跨 stage 传递只靠工作区里的 `dist/`（wheel）与 `release/`（产物）。
2. **Linux 与 Windows 共用一次 wheel 构建**：Linux stage 负责 `fetch_rg.sh --all` + `uv build --wheel` + 版本一致性校验 + `check_wheel.py --all-ripgrep`；Windows stage 直接取 `dist/*.whl`，不再重复构建与探针，缩短总时长。
3. **Linux 三元组不能混用**（源码 `scripts/build.sh` 的既有结论）：Rust launcher 目标是 `x86_64-unknown-linux-musl`（静态），内嵌 Python 发行版必须是 `x86_64-unknown-linux-gnu`（musl 发行版只能在 Alpine 运行，`+static` 变体无法 dlopen 扩展模块）。
4. **offline 环境变量组合**（对齐 `scripts/build.sh --offline`）：`PYAPP_DISTRIBUTION_PATH=chrys-offline-dist.tar.gz`、`PYAPP_DISTRIBUTION_PATH_PREFIX=python`、`PYAPP_SKIP_INSTALL=true`、`PYAPP_FULL_ISOLATION=true`、`PYAPP_DISTRIBUTION_PYTHON_PATH=bin/python3`、`PYAPP_DISTRIBUTION_SITE_PACKAGES_PATH=lib/python<minor>/site-packages`；此时**禁止**同时设置 `PYAPP_DISTRIBUTION_SOURCE` 与 `PYAPP_PROJECT_PATH`（PyApp `build.rs` 会 panic）。
5. **两个平台的 `PYAPP_*` 必须子 shell 隔离**：Linux 用 `( ... )` 包住 offline 变量，Windows 用另一个 `( ... )` 包住 pip 变量，避免上一段的环境泄漏到下一段。
6. **离线发行版直接复用仓库脚本**：`scripts/build_offline_dist.sh --dist-url <gnu 发行版 URL> --wheel <whl> --output <pyapp 目录>/chrys-offline-dist.tar.gz`，它自带 `uv export --locked`（依赖 `uv.lock`）、manylinux_2_17 wheel 选择、`offline_wheel_overrides.txt` 的 Pillow 替代 wheel 校验、import 探针与全量 ELF glibc 符号扫描，**不重写这些逻辑**。
7. **无法跑 Windows exe，Linux 可以**：Windows 仍用 `file` 判定 PE32+ 与体积；Linux 额外做真实冒烟（`HTTP_PROXY/HTTPS_PROXY/ALL_PROXY=http://127.0.0.1:1`、`NO_PROXY=""`），先冷启再热启，期间不清 HOME。
8. **发布链路不变**：`git:release`（`overlying` 默认 false）→ `cnbcool/attachments`（`tag: ${TAG}`，附件 `./release/*.tar.gz`、`./release/*.zip`、`./release/SHA256SUMS.txt`），顺序不可调换。

## 流水线结构
```mermaid
flowchart LR
    A[web_trigger_build_release<br/>输入 TAG] --> B[build-linux-x86_64<br/>musl launcher + gnu offline dist<br/>冒烟 + glibc 2.17 + tar.gz]
    B --> C[build-windows-x86_64<br/>复用 dist wheel + mingw 交叉<br/>PE32+ 校验 + zip]
    C --> D[checksums<br/>release/SHA256SUMS.txt]
    D --> E[publish-release<br/>git:release tag=TAG]
    E --> F[upload-release-assets<br/>tar.gz + zip + SHA256SUMS]
```

## 实施要点
- **保持既有注释风格**：配置内注释继续解释「为什么」（stage 为何合并、gnu 与 musl 的区别、为何两个构建要子 shell 隔离、同标签重跑会重建 Release）。
- **性能**：apt 只装必需包；Windows stage 不再安装 uv、不再跑 `check_wheel.py`；`runner.cpus: 8` 覆盖 cargo 与 offline dist 的主要耗时。
- **失败即停**：版本不一致、`build_offline_dist.sh` 失败（glibc 超限或 wheel 缺失）、launcher 非 ELF/PE、体积异常、冒烟失败都应让流水线失败，不产出半成品 Release。
- **影响面控制**：仅改动 4 个文件（3 个 CNB 配置 + 1 个架构守卫），不触碰 `.github/workflows/*`、不改 Python 源码、不改文档（docs 中无发版流程描述）。
- **守卫同步**：`tests/architecture/test_python_pin.py` 的 `.cnb/workflows/cd-windows.yml` 键改为 `.cnb/workflows/cd.yml`，保持 `PYTHON_BUILD_STANDALONE_RELEASE` 与 `.python-version`、`cd.yml`、`build.sh`、`build.ps1` 一致；`scripts/chrys_test.py` 的 `.cnb/workflows/**` watch 已存在，无需再改。

## 目录结构（仅列受影响文件）
```
/workspace/
├── .cnb.yml                                   # [MODIFY] include 改为 .cnb/workflows/cd.yml
├── .cnb/
│   ├── web_trigger.yml                        # [MODIFY] 按钮改名、event 改 web_trigger_build_release、description 更新
│   └── workflows/
│       ├── cd.yml                             # [NEW] 由 cd-windows.yml 改写：Linux + Windows + checksums + release + attach
│       └── cd-windows.yml                     # [DELETE] 内容并入 cd.yml
└── tests/architecture/
    └── test_python_pin.py                     # [MODIFY] 守卫字典键改 .cnb/workflows/cd.yml
```

`cd.yml` 各 stage 要求：
- `build-linux-x86_64`：apt `musl-tools file` + `rustup target add x86_64-unknown-linux-musl` + uv 0.13.7 → `fetch_rg.sh --all` → `uv build --wheel` → TAG/版本校验 → `check_wheel.py --all-ripgrep` → PyApp 解包到 `build/pyapp-linux` → `scripts/cnb/patch_pyapp.sh` → `build_offline_dist.sh`（gnu 发行版 URL、`--output <pyapp>/chrys-offline-dist.tar.gz`）→ offline 变量下 `cargo build --release --target x86_64-unknown-linux-musl` → 复制为 `icode` + `chmod +x` + `file`/体积校验 → 关网冒烟（冷/热 `--version`、`serve --help`、`acp --help`）→ `release/icode-linux-x86_64-v<ver>-offline.tar.gz`。
- `build-windows-x86_64`：apt `mingw-w64 zip file` + `rustup target add x86_64-pc-windows-gnu` + `windres` 软链 → 复用 `dist/*.whl` → PyApp 解包到 `build/pyapp-windows` → 补丁 → pip 变量下 `cargo build --target x86_64-pc-windows-gnu` → `file` 校验 PE32+ 与体积 → `release/icode-windows-x86_64-v<ver>-pip.zip`。
- `checksums`：在 `release/` 内 `sha256sum *.tar.gz *.zip > SHA256SUMS.txt` 并打印。
- `publish-release` / `upload-release-assets`：见上，附件同时覆盖两个平台包与校验和。


### Skill
- **cnb-pipeline**
  - Purpose: 按 CNB 官方规范改写流水线（stage 结构、runner、插件任务参数、事件名），并做「结构 / 事件 / 变量 / 插件参数 / 骨架」逐项核对
  - Expected outcome: `.cnb.yml`、`.cnb/web_trigger.yml`、`.cnb/workflows/cd.yml` 全部符合文档，事件与按钮一致，能给出首次跑通排查清单
- **cnb-docs**
  - Purpose: 落笔前核对 `web_trigger` 按钮与事件约定、`git:release` 与 `cnbcool/attachments` 的参数、`include` 与 stage 语义原文
  - Expected outcome: 关键字段以官方文档原文为据，避免事件名或参数名凭记忆出错
