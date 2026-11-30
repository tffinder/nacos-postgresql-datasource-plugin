/*
 * Copyright 1999-2022 Alibaba Group Holding Ltd.
 *
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *      http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 */

package com.alibaba.nacos.plugin.datasource.impl.postgresql;

import com.alibaba.nacos.common.utils.CollectionUtils;
import com.alibaba.nacos.common.utils.StringUtils;
import com.alibaba.nacos.plugin.datasource.constants.DatabaseTypeConstant;
import com.alibaba.nacos.plugin.datasource.constants.FieldConstant;
import com.alibaba.nacos.plugin.datasource.dialect.DatabaseDialect;
import com.alibaba.nacos.plugin.datasource.manager.DatabaseDialectManager;
import com.alibaba.nacos.plugin.datasource.mapper.AbstractMapper;
import com.alibaba.nacos.plugin.datasource.mapper.HistoryConfigInfoMapper;
import com.alibaba.nacos.plugin.datasource.model.MapperContext;
import com.alibaba.nacos.plugin.datasource.model.MapperResult;

import java.util.ArrayList;
import java.util.Collections;
import java.util.List;

/**
 * The postgresql implementation of HistoryConfigInfoMapper.
 *
 * @author Long Yu
 **/
public class HistoryConfigInfoMapperByPostgresql extends AbstractMapper implements HistoryConfigInfoMapper {

    // Existing installations may use CHAR(10), whose padding must not escape into Nacos opType values.
    private static final String OPERATION_TYPE_COLUMN = "RTRIM(op_type) AS op_type";

    private static final String HISTORY_LIST_COLUMNS = "nid,data_id,group_id,tenant_id,app_name,src_ip,src_user,"
            + OPERATION_TYPE_COLUMN + ",publish_type,gray_name,ext_info,gmt_create,gmt_modified";

    private static final String HISTORY_DETAIL_COLUMNS = "nid,data_id,group_id,tenant_id,app_name,content,md5,src_user,"
            + "src_ip," + OPERATION_TYPE_COLUMN
            + ",publish_type,gray_name,ext_info,gmt_create,gmt_modified,encrypted_data_key";

    private final DatabaseDialect databaseDialect = DatabaseDialectManager.getInstance()
            .getDialect(DatabaseTypeConstant.POSTGRESQL);

    @Override
    public String select(List<String> columns, List<String> where) {
        List<String> normalizedColumns = new ArrayList<>(columns.size());
        for (String column : columns) {
            normalizedColumns.add("op_type".equalsIgnoreCase(column.trim()) ? OPERATION_TYPE_COLUMN : column);
        }
        return super.select(normalizedColumns, where);
    }

    @Override
    public MapperResult findDeletedConfig(MapperContext context) {
        String sql = "SELECT id," + HISTORY_DETAIL_COLUMNS + " FROM his_config_info WHERE op_type = 'D' "
                + "AND publish_type = ? AND gmt_modified >= ? AND nid > ? ORDER BY nid LIMIT ?";
        return new MapperResult(sql, CollectionUtils.list(context.getWhereParameter(FieldConstant.PUBLISH_TYPE),
                context.getWhereParameter(FieldConstant.START_TIME), context.getWhereParameter(FieldConstant.LAST_MAX_ID),
                context.getWhereParameter(FieldConstant.PAGE_SIZE)));
    }

    @Override
    public MapperResult findConfigHistoryFetchRows(MapperContext context) {
        String sql = "SELECT " + HISTORY_LIST_COLUMNS + " FROM his_config_info "
                + "WHERE data_id = ? AND group_id = ? AND tenant_id = ? ORDER BY nid DESC";
        return new MapperResult(sql, CollectionUtils.list(context.getWhereParameter(FieldConstant.DATA_ID),
                context.getWhereParameter(FieldConstant.GROUP_ID), context.getWhereParameter(FieldConstant.TENANT_ID)));
    }

    @Override
    public MapperResult pageFindConfigHistoryFetchRows(MapperContext context) {
        MapperResult history = findConfigHistoryFetchRows(context);
        return new MapperResult(history.getSql() + " LIMIT " + context.getPageSize() + " OFFSET " + context.getStartRow(),
                history.getParamList());
    }

    @Override
    public MapperResult detailPreviousConfigHistory(MapperContext context) {
        String sql = "SELECT " + HISTORY_DETAIL_COLUMNS
                + " FROM his_config_info WHERE nid = (SELECT max(nid) FROM his_config_info WHERE id = ?)";
        return new MapperResult(sql, Collections.singletonList(context.getWhereParameter(FieldConstant.ID)));
    }

    @Override
    public MapperResult getNextHistoryInfo(MapperContext context) {
        Object grayName = context.getWhereParameter(FieldConstant.GRAY_NAME);
        if (grayName == null) {
            grayName = context.getContextParameter(FieldConstant.GRAY_NAME);
        }
        boolean matchGrayName = grayName != null && StringUtils.isNotBlank(grayName.toString());
        String sql = "SELECT " + HISTORY_DETAIL_COLUMNS + " FROM his_config_info "
                + "WHERE data_id = ? AND group_id = ? AND tenant_id = ? AND publish_type = ? "
                + (matchGrayName ? "AND gray_name = ? " : "") + "AND nid > ? ORDER BY nid LIMIT 1";
        List<Object> parameters = CollectionUtils.list(context.getWhereParameter(FieldConstant.DATA_ID),
                context.getWhereParameter(FieldConstant.GROUP_ID), context.getWhereParameter(FieldConstant.TENANT_ID),
                context.getWhereParameter(FieldConstant.PUBLISH_TYPE));
        if (matchGrayName) {
            parameters.add(grayName);
        }
        parameters.add(context.getWhereParameter(FieldConstant.NID));
        return new MapperResult(sql, parameters);
    }

    @Override
    public MapperResult removeConfigHistory(MapperContext context) {
        // id is the configuration id shared by many history rows; nid is the history primary key.
        String sql = "WITH expired AS (SELECT nid FROM his_config_info WHERE gmt_modified < ? "
                + "ORDER BY gmt_modified, nid LIMIT ?) "
                + "DELETE FROM his_config_info WHERE nid IN (SELECT nid FROM expired)";
        return new MapperResult(sql, CollectionUtils.list(context.getWhereParameter(FieldConstant.START_TIME),
                context.getWhereParameter(FieldConstant.LIMIT_SIZE)));
    }

    @Override
    public String getFunction(String functionName) {
        return databaseDialect.getFunction(functionName);
    }

    @Override
    public String getDataSource() {
        return DatabaseTypeConstant.POSTGRESQL;
    }
}
