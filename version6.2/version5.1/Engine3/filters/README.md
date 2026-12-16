# 滤镜框架（Engine3/filters）

给 XP3 读取层用的可插拔调度器：引擎只调 6 个 C 函数，算法与规则全在插件侧。

## 现状

- C++17，无第三方依赖，模拟器/真机静态库均可编译（`工具/构建滤镜库.sh`）。
- 已实现：注册表、清单加载、按扩展名/配置选链、依赖拓扑与环检测、链式执行、失败回退、超时/取消占位、C 接口。
- 已内置三个占位插件（仅用于验证调度，不含任何真实厂商算法）：
  - `local.demo.passthrough`：命中但不动数据；
  - `local.demo.xor8`：需要显式配置 `key=` 才启用；
  - `local.demo.chain`：声明 `requires`，由执行器展开。
- 单元测试：`bash 工具/测试滤镜.sh`，16 项断言全部通过。
- 已链接进 version3.2 的 App，启动时初始化并可在设置页看到版本。

## 接口

见 [include/eki_filters.h](include/eki_filters.h)：

```c
int eki_filters_init(const char *manifest_dir_utf8);
int eki_filters_reload(void);
int eki_filters_set_game_config(const char *game_id, const char *config_text);
eki_filter_result_t eki_filters_transform(const eki_filter_meta_t *meta,
                                          eki_filter_buffer_t buffer);
uint32_t eki_filters_version(void);
const char *eki_filters_last_plugin(void);
```

`eki_filters_transform` 原地改写 `buffer`，长度不变（流式约束）；返回 `OK / PASSTHROUGH / SKIPPED / ERROR`，调用方在 `ERROR` 时按明文直通。

## 插件清单

插件目录里每个 `*.filter` 是一组 `key=value`：

```
plugin=local.demo.xor8
enabled=1
key=0x5A
```

`config` 里可用 `chain=id1,id2` 显式指定顺序，跳过自动选择。

## 待做

1. 外部插件加载：iOS 不能 dlopen 未签名动态库，计划用两种方式——编译期注册（静态插件）+ 沙箱脚本插件（规则/脚本解释器）。
2. 与 KrKr2-Next 的 `TVPXP3ArchiveExtractionFilter` 挂钩，见 [../README.md](../README.md)。
3. 用户插件导入 UI、签名校验、审计日志。
