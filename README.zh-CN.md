# Nacos 2.5.5 PostgreSQL 数据源插件

这是面向 **Nacos Server 2.5.5** 的独立 PostgreSQL 数据源插件。`all` JAR 已包含 PostgreSQL JDBC 驱动、基础 Mapper 和 SPI 描述文件；Nacos SPI 使用 `provided` 依赖，不会重复打包进插件。

[English documentation](README.md)

请使用**2.5.5.2或更高版本**。2.5.5.1已被替代：旧版继承的历史清理SQL可能连带删除同一配置尚未过期的历史，以及不同配置共享`id=0`的新增历史。补丁改为按历史主键`nid`清理，保留截止时刻及之后的记录，并严格遵守每批删除上限。

## 适配范围

| 组件 | 版本 |
| --- | --- |
| Nacos Server | 2.5.5 |
| PostgreSQL | 支持 14+；Actions 使用 16，本机测试使用 18 |
| Java | Java 8+；JDK 17 编译 Java 8 字节码 |
| PostgreSQL JDBC | 42.7.8 |

本项目基于 [nacos-group/nacos-plugin 的 2.5.x.1 标签](https://github.com/nacos-group/nacos-plugin/tree/2.5.x.1)（提交 `fce4e2277132bbf4b4b192acc40550f384a02305`），保留 Apache License 2.0 许可和原有版权声明。它不是 Nacos 官方发布版本，也不表示兼容所有 Nacos 2.x；应使用与 Nacos 次版本匹配的 Release，并先在测试环境验证。

## 相对旧版插件的修复

- 直接使用 Nacos 2.5.5 公开 SPI，不再依赖 Maven Central 工件中不存在的 MySQL Mapper 实现类，也不再要求先构建整套 Nacos。
- 修复灰度配置导出中的MySQL分页语法，补齐历史记录`ext_info`、`publish_type`、`gray_name`字段；所有历史读取统一去除旧库`CHAR(10)`操作码的补空格，并修复下一条历史记录的灰度名称筛选。
- 修复配置模糊搜索中缺失的 `group_id LIKE ?` 占位符，正确处理 `NEED_CONTENT=false`。
- 历史清理按唯一主键`nid`执行确定顺序的限量删除，同一配置尚未过期及恰好位于截止时刻的历史不会被连带删除。
- 为偏移分页增加稳定排序，修正容量表及标签查询的 PostgreSQL 语法。
- 建库脚本不包含 `DROP TABLE`，已有同名表时会失败而不是清除数据。

## 内置PG插件的Nacos二进制包与离线镜像

[v2.5.5.2 Release](https://github.com/tffinder/nacos-postgresql-datasource-plugin/releases/tag/v2.5.5.2)同时提供以下完整发行包：

| 架构 | Linux二进制包（内置Java 17） | Docker离线镜像（使用`docker load`导入） |
| --- | --- | --- |
| amd64 / x86_64 | `nacos-postgresql-2.5.5.2-linux-amd64.tar.gz` | `nacos-postgresql-2.5.5.2-image-amd64.tar.gz` |
| arm64 / aarch64 | `nacos-postgresql-2.5.5.2-linux-arm64.tar.gz` | `nacos-postgresql-2.5.5.2-image-arm64.tar.gz` |

均内置官方Nacos 2.5.5、本项目PG插件、建库SQL及对应架构的Eclipse Temurin JRE 17，PostgreSQL使用外部数据库。下载后先验证`SHA256SUMS`；二进制包适用于使用glibc的Linux，解压后无需另装Java。两个架构在各自原生runner上分别完成二进制和镜像测试，上传后再下载实际Release附件复验，通过后公开发布。来源、运行时版本和校验值记录在每个架构的元数据JSON中。

数据库初始化、环境变量、二进制启动、离线镜像导入、鉴权及集群配置见[发行包说明](distribution/README.md)。

## 安装

1. 从 [Releases](https://github.com/tffinder/nacos-postgresql-datasource-plugin/releases) 下载 `nacos-postgresql-datasource-plugin-ext-2.5.5.2-all.jar`、`nacos-pg.sql` 和 `SHA256SUMS`，并验证校验和。
2. **仅限全新的空数据库**：用数据库所有者执行 `nacos-pg.sql`。已有表时脚本会报错；不要在生产数据库上执行全新安装脚本。
3. 将 `all` JAR 放入 `${nacos.home}/plugins/`，不要同时放另一个 PostgreSQL 驱动或 PostgreSQL Mapper 插件。
4. 修改 `conf/application.properties`：

   ```properties
   spring.sql.init.platform=postgresql
   db.num=1
   db.pool.config.driverClassName=org.postgresql.Driver
   db.url.0=jdbc:postgresql://127.0.0.1:5432/nacos
   db.user.0=nacos
   db.password.0=请替换为强密码
   ```

5. 按 Nacos 原来的 standalone 或 cluster 方式启动。启动脚本会自动传入 `-Dloader.path=${BASE_DIR}/plugins,...`。检查日志中 `MapperManager` 是否成功注册 `postgresql`，并确认没有 SQL 异常。

集群每个节点都需安装相同 JAR 并连接同一外部数据库。本插件不负责 Derby/MySQL 数据迁移。

### 已有数据库升级

**升级前停止 Nacos，完成并验证数据库备份。** 不提供适用于所有历史版本的通用升级 SQL。请对比现有表结构、Nacos 2.5.5 官方表结构和本项目建库脚本，尤其检查 `config_info_gray`、`encrypted_data_key` 以及历史表的 `ext_info`、`publish_type`、`gray_name`。只添加经审阅、与当前旧版本匹配的变更，并先在备份恢复环境验证。不要删除或重建已有数据的表；本项目的 `nacos-pg.sql` 不是升级脚本。

## 构建与测试

```bash
mvn -B -ntp clean verify
```

测试会启动真正的嵌入式 PostgreSQL，执行建库脚本、发现 SPI，并对配置查询、灰度导出、历史元数据及清理、标签和容量表 SQL 做实际数据库验证，而不是仅比较 SQL 字符串。

GitHub Actions启动官方Nacos 2.5.5连接PostgreSQL 16，验证正式配置CRUD、beta灰度CRUD、历史列表及详情的内容/MD5/元数据和异常日志。amd64与arm64使用各自原生runner验证二进制包与镜像；附件上传草稿Release后，两种架构分别重新下载实际附件、校验SHA256和包身份，并以下载的独立JAR、二进制包、离线镜像在新数据库上重复完整测试。全部通过才公开发布Release。

## 近期版本与相关插件调研

截至 2026-11-23，本次调研范围内的 Nacos 2.x 最近版本为 **2.5.5、2.5.4、2.5.3、2.5.2、2.5.1、2.5.0**；Nacos 3.x 不属于本项目适配目标。

- [nacos-group/nacos-plugin](https://github.com/nacos-group/nacos-plugin)：官方插件源码，存在 2.5.x.1 标签，但该标签 Release 没有可直接使用的插件 JAR，源码存在上述兼容问题。
- [pig-mesh/nacos-datasource-plugin-pg](https://github.com/pig-mesh/nacos-datasource-plugin-pg)：当前源码转向 Nacos 3.x，并非本次 2.5.5 适配版本。
- [wuchubuzai2018/nacos-datasource-extend-plugins](https://github.com/wuchubuzai2018/nacos-datasource-extend-plugins)：基于 Nacos 2.2.0，已不维护。
- [apegeek/nacos-datasource-plugin-ext](https://github.com/apegeek/nacos-datasource-plugin-ext)：基于 Nacos 2.2.3。

许可：[Apache License 2.0](LICENSE)。Nacos 与 PostgreSQL 是独立项目，适用各自许可证和商标。
