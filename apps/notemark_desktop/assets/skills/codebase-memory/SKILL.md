---
name: codebase-memory
description: 在已绑定的项目中探索代码结构、定位符号、跟踪调用关系并核对改动影响。
---

# 项目代码探索

先看本轮提供的 `codebase_*` 工具，只调用实际可用的查询。应用负责选择当前项目和维护索引，无需指定仓库、项目或输出格式。没有查询工具、索引尚未就绪或覆盖不全时，用本轮可用的文件工具核对源码。

## 选择查询

- 了解项目布局时，用 `codebase_get_architecture`。查找入口或定义时，用 `codebase_search_graph`，结合文件路径和限定名区分同名符号。
- 追踪调用时，用 `codebase_trace_path`。需要跨多层关系时，先用 `codebase_get_graph_schema` 核对节点和关系，再用 `codebase_query_graph` 做有界查询。
- 阅读实现时，用 `codebase_get_file_outline` 查看文件结构，用 `codebase_get_code_snippet` 查看具体符号。查找字符串、配置项或动态调用时，用 `codebase_search_code` 或直接搜索源码。
- 审查改动时，用 `codebase_detect_changes` 缩小检查范围，再核对实际差异、调用方和测试。

## 核对结论

结果标明还有下一页时，按工具参数用返回的游标续查。结果缺失时，用 `codebase_index_status` 检查索引状态，用 `codebase_check_index_coverage` 核对相关文件。没有查到关系时，先检查源码再判断。引用文件时给出项目相对路径和行号，写入记忆的文件引用采用 `code:仓库相对路径`。
