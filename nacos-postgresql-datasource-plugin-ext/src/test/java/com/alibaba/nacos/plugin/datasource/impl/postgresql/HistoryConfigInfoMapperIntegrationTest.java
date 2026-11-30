/*
 * Copyright 1999-2022 Alibaba Group Holding Ltd.
 * Licensed under the Apache License, Version 2.0.
 */
package com.alibaba.nacos.plugin.datasource.impl.postgresql;

import com.alibaba.nacos.plugin.datasource.constants.FieldConstant;
import com.alibaba.nacos.plugin.datasource.model.MapperContext;
import com.alibaba.nacos.plugin.datasource.model.MapperResult;
import io.zonky.test.db.postgres.embedded.EmbeddedPostgres;
import org.junit.jupiter.api.AfterAll;
import org.junit.jupiter.api.BeforeAll;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.ValueSource;

import javax.sql.DataSource;
import java.sql.Connection;
import java.sql.PreparedStatement;
import java.sql.ResultSet;
import java.sql.SQLException;
import java.sql.Statement;
import java.sql.Timestamp;
import java.util.Arrays;
import java.util.Collections;
import java.util.List;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

/** Regression coverage for both existing fixed-width and fresh variable-width history schemas. */
class HistoryConfigInfoMapperIntegrationTest {

    private static final String DATA_ID = "fixed-width-history.properties";
    private static final String EXT_INFO = "{\"source\":\"legacy-history-test\"}";
    private static final Timestamp MODIFIED = Timestamp.valueOf("2026-01-01 12:00:00");

    private static EmbeddedPostgres postgres;
    private static DataSource dataSource;

    @BeforeAll
    static void startPostgres() throws Exception {
        postgres = EmbeddedPostgres.builder().start();
        dataSource = postgres.getPostgresDatabase();
        // Intentionally model the legacy CHAR(10) schema independently of the fresh-install SQL file.
        try (Connection connection = dataSource.getConnection(); Statement statement = connection.createStatement()) {
            statement.execute("CREATE TABLE his_config_info (id BIGINT NOT NULL, nid BIGSERIAL PRIMARY KEY, "
                    + "data_id VARCHAR(255) NOT NULL, group_id VARCHAR(128) NOT NULL, tenant_id VARCHAR(128) NOT NULL, "
                    + "app_name VARCHAR(128), content TEXT NOT NULL, md5 VARCHAR(32), "
                    + "gmt_create TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP, "
                    + "gmt_modified TIMESTAMP NOT NULL, src_user TEXT, src_ip VARCHAR(50), op_type CHAR(10), "
                    + "publish_type VARCHAR(50), gray_name VARCHAR(50), ext_info TEXT, "
                    + "encrypted_data_key VARCHAR(1024) NOT NULL DEFAULT '')");
        }
    }

    @AfterAll
    static void stopPostgres() throws Exception {
        if (postgres != null) {
            postgres.close();
        }
    }

    @ParameterizedTest(name = "history read projections normalize {0}")
    @ValueSource(strings = {"CHAR(10)", "VARCHAR(10)"})
    void normalizesOperationTypesAcrossHistoryReads(String operationColumnType) throws Exception {
        try (Connection connection = dataSource.getConnection(); Statement statement = connection.createStatement()) {
            statement.execute("TRUNCATE his_config_info");
            statement.execute("ALTER TABLE his_config_info ALTER COLUMN op_type TYPE " + operationColumnType);
        }
        HistoryConfigInfoMapperByPostgresql mapper = new HistoryConfigInfoMapperByPostgresql();
        List<String> operations = Arrays.asList("I", "U", "D");
        for (int i = 0; i < operations.size(); i++) {
            insertHistory(mapper, i + 1, 100L, operations.get(i), "formal", "");
        }
        // Prove that this is real PostgreSQL CHAR padding, not a fixture already trimmed by JDBC.
        try (Connection connection = dataSource.getConnection(); Statement statement = connection.createStatement();
                ResultSet rows = statement.executeQuery("SELECT op_type FROM his_config_info WHERE nid = 1")) {
            assertTrue(rows.next());
            assertEquals("CHAR(10)".equals(operationColumnType) ? "I         " : "I", rows.getString("op_type"));
        }

        MapperContext context = historyContext(0, 10);
        assertHistoryRows(mapper.findConfigHistoryFetchRows(context), false, "D", "U", "I");
        assertHistoryRows(mapper.pageFindConfigHistoryFetchRows(context), false, "D", "U", "I");
        for (int i = 0; i < operations.size(); i++) {
            MapperContext page = historyContext(i, 1);
            assertHistoryRows(mapper.pageFindConfigHistoryFetchRows(page), false, operations.get(2 - i));

            // Match ExternalHistoryConfigInfoPersistServiceImpl.detailConfigHistory's generic select exactly.
            String detailSql = mapper.select(Arrays.asList("nid", "data_id", "group_id", "tenant_id", "app_name",
                    "content", "md5", "src_user", "src_ip", "op_type", "gmt_create", "gmt_modified", "publish_type",
                    "gray_name", "ext_info", "encrypted_data_key"), Collections.singletonList("nid"));
            assertHistoryRows(new MapperResult(detailSql, Collections.singletonList((Object) (i + 1))), true,
                    operations.get(i));

            MapperContext next = historyContext(0, 10);
            next.putWhereParameter(FieldConstant.PUBLISH_TYPE, "formal");
            next.putWhereParameter(FieldConstant.GRAY_NAME, "");
            next.putWhereParameter(FieldConstant.NID, (long) i);
            assertHistoryRows(mapper.getNextHistoryInfo(next), true, operations.get(i));
        }
        // A generic projection ending in op_type must also retain its JDBC column label and normalize padding.
        String operationSql = mapper.select(Arrays.asList("nid", " OP_TYPE "), Collections.singletonList("nid"));
        try (Connection connection = dataSource.getConnection();
                PreparedStatement statement = connection.prepareStatement(operationSql)) {
            statement.setLong(1, 2L);
            try (ResultSet rows = statement.executeQuery()) {
                assertTrue(rows.next());
                assertEquals("U", rows.getString("op_type"));
                assertFalse(rows.next());
            }
        }

        MapperContext previous = new MapperContext();
        previous.putWhereParameter(FieldConstant.ID, 100L);
        assertHistoryRows(mapper.detailPreviousConfigHistory(previous), true, "D");
        MapperContext deleted = new MapperContext();
        deleted.putWhereParameter(FieldConstant.PUBLISH_TYPE, "formal");
        deleted.putWhereParameter(FieldConstant.START_TIME, MODIFIED);
        deleted.putWhereParameter(FieldConstant.LAST_MAX_ID, 0L);
        deleted.putWhereParameter(FieldConstant.PAGE_SIZE, 10);
        assertHistoryRows(mapper.findDeletedConfig(deleted), true, "D");
        deleted.putWhereParameter(FieldConstant.LAST_MAX_ID, 3L);
        assertHistoryRows(mapper.findDeletedConfig(deleted), true);

        // The Nacos service puts gray_name in WHERE parameters, not context parameters.
        insertHistory(mapper, 4L, 200L, "I", "gray", "other-gray");
        insertHistory(mapper, 5L, 300L, "U", "gray", "target-gray");
        MapperContext nextGray = historyContext(0, 10);
        nextGray.putWhereParameter(FieldConstant.PUBLISH_TYPE, "gray");
        nextGray.putWhereParameter(FieldConstant.GRAY_NAME, "target-gray");
        nextGray.putWhereParameter(FieldConstant.NID, 3L);
        assertHistoryRows(mapper.getNextHistoryInfo(nextGray), true, "U");
        // Keep the interface's context-parameter calling convention usable as well.
        nextGray.putWhereParameter(FieldConstant.GRAY_NAME, null);
        nextGray.putContextParameter(FieldConstant.GRAY_NAME, "target-gray");
        assertHistoryRows(mapper.getNextHistoryInfo(nextGray), true, "U");
    }

    @ParameterizedTest(name = "history cleanup preserves retention and batch limits with {0}")
    @ValueSource(strings = {"CHAR(10)", "VARCHAR(10)"})
    void cleanupDeletesOnlyExpiredHistoryPrimaryKeys(String operationColumnType) throws Exception {
        try (Connection connection = dataSource.getConnection(); Statement statement = connection.createStatement()) {
            statement.execute("TRUNCATE his_config_info");
            statement.execute("ALTER TABLE his_config_info ALTER COLUMN op_type TYPE " + operationColumnType);
        }
        HistoryConfigInfoMapperByPostgresql mapper = new HistoryConfigInfoMapperByPostgresql();
        // Old, boundary and recent histories deliberately share the same configuration id.
        for (long nid = 1; nid <= 5; nid++) {
            insertHistory(mapper, nid, 100L, "U", "formal", "");
        }
        insertHistory(mapper, 6L, 200L, "U", "formal", "");
        // Nacos also writes id=0 for INSERT histories of unrelated configurations.
        insertHistory(mapper, 7L, 0L, "I", "formal", "");
        insertHistory(mapper, 8L, 0L, "I", "formal", "");
        try (Connection connection = dataSource.getConnection(); Statement statement = connection.createStatement()) {
            statement.execute("UPDATE his_config_info SET data_id = 'different-config.properties' WHERE nid = 8");
            statement.execute("UPDATE his_config_info SET gmt_modified = TIMESTAMP '2026-01-02 12:00:00' WHERE nid = 4");
            statement.execute("UPDATE his_config_info SET gmt_modified = TIMESTAMP '2026-01-03 12:00:00' WHERE nid IN (5,6,8)");
        }
        MapperContext cleanup = new MapperContext();
        cleanup.putWhereParameter(FieldConstant.START_TIME, Timestamp.valueOf("2026-01-02 12:00:00"));
        cleanup.putWhereParameter(FieldConstant.LIMIT_SIZE, 1);
        assertEquals(1, executeCleanup(mapper, cleanup));
        assertRemainingHistory(2, 3, 4, 5, 6, 7, 8);

        cleanup.putWhereParameter(FieldConstant.LIMIT_SIZE, 0);
        assertEquals(0, executeCleanup(mapper, cleanup));
        assertRemainingHistory(2, 3, 4, 5, 6, 7, 8);
        cleanup.putWhereParameter(FieldConstant.LIMIT_SIZE, 2);
        assertEquals(2, executeCleanup(mapper, cleanup));
        assertRemainingHistory(4, 5, 6, 7, 8);
        assertEquals(1, executeCleanup(mapper, cleanup));
        assertRemainingHistory(4, 5, 6, 8);
        assertEquals(0, executeCleanup(mapper, cleanup));
        assertRemainingHistory(4, 5, 6, 8);
    }

    private static int executeCleanup(HistoryConfigInfoMapperByPostgresql mapper, MapperContext context)
            throws SQLException {
        try (Connection connection = dataSource.getConnection();
                PreparedStatement statement = prepare(connection, mapper.removeConfigHistory(context))) {
            return statement.executeUpdate();
        }
    }

    private static void assertRemainingHistory(long... nids) throws SQLException {
        try (Connection connection = dataSource.getConnection(); Statement statement = connection.createStatement();
                ResultSet rows = statement.executeQuery("SELECT nid FROM his_config_info ORDER BY nid")) {
            for (long nid : nids) {
                assertTrue(rows.next());
                assertEquals(nid, rows.getLong("nid"));
            }
            assertFalse(rows.next());
        }
    }

    private static MapperContext historyContext(int offset, int pageSize) {
        MapperContext context = new MapperContext(offset, pageSize);
        context.putWhereParameter(FieldConstant.DATA_ID, DATA_ID);
        context.putWhereParameter(FieldConstant.GROUP_ID, "TEST");
        context.putWhereParameter(FieldConstant.TENANT_ID, "history-tenant");
        return context;
    }

    private static void insertHistory(HistoryConfigInfoMapperByPostgresql mapper, long nid, long id, String operation,
            String publishType, String grayName) throws SQLException {
        String sql = mapper.insert(Arrays.asList("nid", "id", "data_id", "group_id", "tenant_id", "app_name",
                "content", "md5", "src_user", "src_ip", "op_type", "publish_type", "gray_name", "ext_info",
                "gmt_modified", "encrypted_data_key"));
        List<Object> values = Arrays.asList(nid, id, DATA_ID, "TEST", "history-tenant", "history-app",
                "content-" + operation, "md5-" + operation, "history-user", "127.0.0.1", operation, publishType,
                grayName, EXT_INFO, MODIFIED, "key-" + operation);
        try (Connection connection = dataSource.getConnection();
                PreparedStatement statement = prepare(connection, new MapperResult(sql, values))) {
            assertEquals(1, statement.executeUpdate());
        }
    }

    private static void assertHistoryRows(MapperResult query, boolean detail, String... operations) throws SQLException {
        try (Connection connection = dataSource.getConnection();
                PreparedStatement statement = prepare(connection, query); ResultSet rows = statement.executeQuery()) {
            for (String operation : operations) {
                assertTrue(rows.next(), query.getSql());
                assertEquals(operation, rows.getString("op_type"), query.getSql());
                // Read every column required by Nacos 2.5.5's history list/detail row mappers.
                assertTrue(rows.getLong("nid") > 0);
                assertEquals(DATA_ID, rows.getString("data_id"));
                assertEquals("TEST", rows.getString("group_id"));
                assertEquals("history-tenant", rows.getString("tenant_id"));
                assertEquals("history-app", rows.getString("app_name"));
                assertEquals("history-user", rows.getString("src_user"));
                assertEquals("127.0.0.1", rows.getString("src_ip"));
                assertNotNull(rows.getString("publish_type"));
                assertNotNull(rows.getString("gray_name"));
                assertEquals(EXT_INFO, rows.getString("ext_info"));
                assertNotNull(rows.getTimestamp("gmt_create"));
                assertEquals(MODIFIED, rows.getTimestamp("gmt_modified"));
                if (detail) {
                    assertEquals("content-" + operation, rows.getString("content"));
                    assertEquals("md5-" + operation, rows.getString("md5"));
                    assertEquals("key-" + operation, rows.getString("encrypted_data_key"));
                }
            }
            assertFalse(rows.next(), query.getSql());
        }
    }

    private static PreparedStatement prepare(Connection connection, MapperResult query) throws SQLException {
        PreparedStatement statement = connection.prepareStatement(query.getSql());
        List<Object> values = query.getParamList();
        for (int i = 0; i < values.size(); i++) {
            statement.setObject(i + 1, values.get(i));
        }
        return statement;
    }
}
