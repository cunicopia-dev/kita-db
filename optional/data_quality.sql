-- kita-db optional pack: data_quality
-- tables: kita_dq_rules, kita_dq_results, kita_function_log
-- extends: nothing
-- pairs with: kita-batch (scheduled sweeps), kita-lakehouse (checks on model tables)
-- requires: core only (apply core/ first; no other pack needed)
--
-- SQL-first data quality framework. Register a rule as a query that returns
-- violating rows; dq_run_rule / dq_run_group / dq_run_all / dq_run_for_table
-- execute and persist results. kita_dq_results is partitioned by month on
-- check_date: this file creates the current month plus the next two, so
-- re-run it monthly (a kita-batch job or pg_cron) to keep partitions ahead.
-- kita_function_log records dq_run_all sweeps.
-- (kita_dq_results_YYYY_MM partitions are not counted as tables.)
--
-- Idempotent: safe to re-run. Apply with ./deploy.sh data_quality

SET statement_timeout = 0;
-- ----------------------------------------------------------------------
-- Function: app.dq_get_recent_failures
CREATE OR REPLACE FUNCTION app.dq_get_recent_failures(p_hours integer DEFAULT 24, p_limit integer DEFAULT 50) RETURNS TABLE(rule_id integer, rule_name character varying, rule_group character varying, target_table character varying, severity character varying, result_level character varying, violation_count bigint, sample_violations jsonb, check_time timestamp with time zone, execution_ms integer)
    LANGUAGE plpgsql
    AS $$
BEGIN
    RETURN QUERY
    SELECT
        r.id AS rule_id,
        r.rule_name,
        r.rule_group,
        r.target_table,
        r.severity,
        res.result_level,
        res.violation_count,
        res.sample_violations,
        res.check_time,
        res.execution_ms
    FROM app.kita_dq_results res
    JOIN app.kita_dq_rules r ON res.rule_id = r.id
    WHERE res.result_level IN ('warn', 'fail')
      AND res.check_time > NOW() - (p_hours || ' hours')::INTERVAL
    ORDER BY
        CASE res.result_level WHEN 'fail' THEN 0 ELSE 1 END,
        CASE r.severity WHEN 'critical' THEN 0 WHEN 'high' THEN 1 WHEN 'medium' THEN 2 ELSE 3 END,
        res.check_time DESC
    LIMIT p_limit;
END;
$$;

COMMENT ON FUNCTION app.dq_get_recent_failures(p_hours integer, p_limit integer) IS 'Get recent failed and warning checks with full details. Useful for debugging and alerting.';

-- ----------------------------------------------------------------------
-- Function: app.dq_get_rule_history
CREATE OR REPLACE FUNCTION app.dq_get_rule_history(p_rule_id integer, p_days integer DEFAULT 7, p_limit integer DEFAULT 100) RETURNS TABLE(check_time timestamp with time zone, passed boolean, result_level character varying, violation_count bigint, violation_pct numeric, execution_ms integer, execution_context character varying, correlation_id character varying)
    LANGUAGE plpgsql
    AS $$
BEGIN
    RETURN QUERY
    SELECT
        res.check_time,
        res.passed,
        res.result_level,
        res.violation_count,
        res.violation_pct,
        res.execution_ms,
        res.execution_context,
        res.correlation_id
    FROM app.kita_dq_results res
    WHERE res.rule_id = p_rule_id
      AND res.check_date >= CURRENT_DATE - p_days
    ORDER BY res.check_time DESC
    LIMIT p_limit;
END;
$$;

COMMENT ON FUNCTION app.dq_get_rule_history(p_rule_id integer, p_days integer, p_limit integer) IS 'Get execution history for a specific rule. Useful for trend analysis and debugging.';

-- ----------------------------------------------------------------------
-- Function: app.dq_health_summary
CREATE OR REPLACE FUNCTION app.dq_health_summary(p_hours integer DEFAULT 24) RETURNS TABLE(rule_group character varying, total_rules bigint, passing bigint, warning bigint, failing bigint, last_check timestamp with time zone)
    LANGUAGE plpgsql
    AS $$
BEGIN
    RETURN QUERY
    WITH latest_results AS (
        SELECT DISTINCT ON (r.rule_group, r.id)
            r.rule_group,
            r.id AS rule_id,
            res.result_level,
            res.check_time
        FROM app.kita_dq_rules r
        LEFT JOIN app.kita_dq_results res ON r.id = res.rule_id
            AND res.check_time > NOW() - (p_hours || ' hours')::INTERVAL
        WHERE r.enabled = TRUE
        ORDER BY r.rule_group, r.id, res.check_time DESC
    )
    SELECT
        lr.rule_group,
        COUNT(*)::BIGINT AS total_rules,
        COUNT(*) FILTER (WHERE lr.result_level = 'pass')::BIGINT AS passing,
        COUNT(*) FILTER (WHERE lr.result_level = 'warn')::BIGINT AS warning,
        COUNT(*) FILTER (WHERE lr.result_level = 'fail')::BIGINT AS failing,
        MAX(lr.check_time) AS last_check
    FROM latest_results lr
    GROUP BY lr.rule_group
    ORDER BY
        COUNT(*) FILTER (WHERE lr.result_level = 'fail') DESC,
        COUNT(*) FILTER (WHERE lr.result_level = 'warn') DESC,
        lr.rule_group;
END;
$$;

COMMENT ON FUNCTION app.dq_health_summary(p_hours integer) IS 'Quick health summary by rule group. Use for dashboards, AI agents, and manual checks. Default lookback is 24 hours.';

-- ----------------------------------------------------------------------
-- Function: app.dq_run_all
CREATE OR REPLACE FUNCTION app.dq_run_all(p_context character varying DEFAULT 'pgcron'::character varying) RETURNS TABLE(rule_id integer, rule_name character varying, passed boolean, result_level character varying, violation_count bigint, execution_ms integer)
    LANGUAGE plpgsql
    AS $$
DECLARE
    v_start TIMESTAMPTZ := clock_timestamp();
    v_total_ms INT;
BEGIN
    RETURN QUERY
    SELECT (app.dq_run_rule(r.id, p_context, NULL, NULL)).*
    FROM app.kita_dq_rules r
    WHERE r.enabled = TRUE
      AND r.check_sql IS NOT NULL
    ORDER BY r.severity DESC, r.rule_group, r.id;

    -- Log to function log if table exists
    BEGIN
        INSERT INTO app.kita_function_log (schema_name, function_name, datetime_executed, user_executed)
        VALUES ('app', 'dq_run_all()', NOW(), current_user);
    EXCEPTION WHEN undefined_table THEN
        -- Table doesn't exist, skip logging
        NULL;
    END;
END;
$$;

COMMENT ON FUNCTION app.dq_run_all(p_context character varying) IS 'Execute all enabled rules. Use for nightly full sweeps. Orders by severity (critical first), then group.';

-- ----------------------------------------------------------------------
-- Function: app.dq_run_for_table
CREATE OR REPLACE FUNCTION app.dq_run_for_table(p_table character varying, p_context character varying DEFAULT 'post_insert'::character varying, p_correlation_id character varying DEFAULT NULL::character varying) RETURNS TABLE(rule_id integer, rule_name character varying, passed boolean, result_level character varying, violation_count bigint, execution_ms integer)
    LANGUAGE plpgsql
    AS $$
BEGIN
    RETURN QUERY
    SELECT (app.dq_run_rule(r.id, p_context, p_correlation_id, 'table')).*
    FROM app.kita_dq_rules r
    WHERE r.target_table = p_table
      AND r.run_on_insert = TRUE
      AND r.enabled = TRUE
      AND r.check_sql IS NOT NULL
    ORDER BY r.severity DESC, r.id;
END;
$$;

COMMENT ON FUNCTION app.dq_run_for_table(p_table character varying, p_context character varying, p_correlation_id character varying) IS 'Execute all post-insert rules for a specific table. Call from batch_accumulator post_insert_function or pipeline hooks.';

-- ----------------------------------------------------------------------
-- Function: app.dq_run_group
CREATE OR REPLACE FUNCTION app.dq_run_group(p_group character varying, p_context character varying DEFAULT 'pgcron'::character varying, p_correlation_id character varying DEFAULT NULL::character varying) RETURNS TABLE(rule_id integer, rule_name character varying, passed boolean, result_level character varying, violation_count bigint, execution_ms integer)
    LANGUAGE plpgsql
    AS $$
BEGIN
    RETURN QUERY
    SELECT (app.dq_run_rule(r.id, p_context, p_correlation_id, 'group')).*
    FROM app.kita_dq_rules r
    WHERE r.rule_group = p_group
      AND r.enabled = TRUE
      AND r.check_sql IS NOT NULL
    ORDER BY r.severity DESC, r.id;
END;
$$;

COMMENT ON FUNCTION app.dq_run_group(p_group character varying, p_context character varying, p_correlation_id character varying) IS 'Execute all enabled rules in a rule_group. Useful for scheduled sweeps (e.g., freshness checks every 6 hours).';

-- ----------------------------------------------------------------------
-- Function: app.dq_run_rule
CREATE OR REPLACE FUNCTION app.dq_run_rule(p_rule_id integer, p_context character varying DEFAULT 'manual'::character varying, p_correlation_id character varying DEFAULT NULL::character varying, p_correlation_type character varying DEFAULT NULL::character varying) RETURNS TABLE(rule_id integer, rule_name character varying, passed boolean, result_level character varying, violation_count bigint, execution_ms integer)
    LANGUAGE plpgsql
    AS $$
DECLARE
    v_rule RECORD;
    v_start TIMESTAMPTZ;
    v_count BIGINT;
    v_total BIGINT;
    v_pct NUMERIC(7,4);
    v_sample JSONB;
    v_passed BOOLEAN;
    v_level VARCHAR(16);
    v_exec_ms INT;
    v_error_msg TEXT;
BEGIN
    v_start := clock_timestamp();

    -- Get rule definition
    SELECT * INTO v_rule
    FROM app.kita_dq_rules r
    WHERE r.id = p_rule_id AND r.enabled = TRUE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Rule % not found or disabled', p_rule_id;
    END IF;

    -- Execute check SQL ONCE - get count AND sample in single query
    -- This is a critical performance optimization: previously we ran check_sql twice
    BEGIN
        EXECUTE format(
            'WITH violations AS (%s)
             SELECT
                 (SELECT COUNT(*) FROM violations),
                 (SELECT COALESCE(jsonb_agg(v), ''[]''::jsonb)
                  FROM (SELECT * FROM violations LIMIT 5) v)',
            v_rule.check_sql
        ) INTO v_count, v_sample;
    EXCEPTION WHEN OTHERS THEN
        -- If check SQL fails, log error and mark as failed
        v_error_msg := SQLERRM;
        v_count := 0;
        v_sample := '[]'::jsonb;
        v_passed := FALSE;
        v_level := 'fail';

        v_exec_ms := EXTRACT(MILLISECONDS FROM clock_timestamp() - v_start)::INT;

        INSERT INTO app.kita_dq_results (
            rule_id, check_time, execution_ms,
            execution_context, correlation_id, correlation_type,
            passed, result_level, violation_count, violation_pct, sample_violations, error_message,
            check_date
        ) VALUES (
            p_rule_id, NOW(), v_exec_ms,
            p_context, p_correlation_id, p_correlation_type,
            v_passed, v_level, v_count, NULL, v_sample, v_error_msg,
            CURRENT_DATE
        );

        RETURN QUERY SELECT p_rule_id, v_rule.rule_name, v_passed, v_level, v_count, v_exec_ms;
        RETURN;
    END;

    -- Calculate percentage if threshold_type = 'percent'
    IF v_rule.threshold_type = 'percent' AND v_rule.target_table IS NOT NULL THEN
        BEGIN
            EXECUTE format('SELECT COUNT(*) FROM app.%I', v_rule.target_table) INTO v_total;
            IF v_total > 0 THEN
                v_pct := (v_count::NUMERIC / v_total::NUMERIC) * 100;
            ELSE
                v_pct := 0;
            END IF;
        EXCEPTION WHEN OTHERS THEN
            v_pct := NULL;
        END;
    END IF;

    -- Determine pass/warn/fail based on threshold type
    IF v_rule.threshold_type = 'percent' AND v_pct IS NOT NULL THEN
        -- Percentage-based thresholds
        IF v_rule.threshold_fail IS NULL THEN
            -- No fail threshold = any violation is failure
            v_passed := v_pct = 0;
            v_level := CASE WHEN v_pct = 0 THEN 'pass' ELSE 'fail' END;
        ELSE
            v_passed := v_pct <= v_rule.threshold_fail;
            v_level := CASE
                WHEN v_rule.threshold_warn IS NOT NULL AND v_pct <= v_rule.threshold_warn THEN 'pass'
                WHEN v_pct <= v_rule.threshold_fail THEN 'warn'
                ELSE 'fail'
            END;
        END IF;
    ELSE
        -- Count-based thresholds
        IF v_rule.threshold_fail IS NULL THEN
            -- No fail threshold = any violation is failure
            v_passed := v_count = 0;
            v_level := CASE WHEN v_count = 0 THEN 'pass' ELSE 'fail' END;
        ELSE
            v_passed := v_count <= v_rule.threshold_fail;
            v_level := CASE
                WHEN v_rule.threshold_warn IS NOT NULL AND v_count <= v_rule.threshold_warn THEN 'pass'
                WHEN v_count <= v_rule.threshold_fail THEN 'warn'
                ELSE 'fail'
            END;
        END IF;
    END IF;

    v_exec_ms := EXTRACT(MILLISECONDS FROM clock_timestamp() - v_start)::INT;

    -- Persist result
    INSERT INTO app.kita_dq_results (
        rule_id, check_time, execution_ms,
        execution_context, correlation_id, correlation_type,
        passed, result_level, violation_count, violation_pct, sample_violations,
        check_date
    ) VALUES (
        p_rule_id, NOW(), v_exec_ms,
        p_context, p_correlation_id, p_correlation_type,
        v_passed, v_level, v_count, v_pct, v_sample,
        CURRENT_DATE
    );

    -- Update rule metadata (last run time)
    UPDATE app.kita_dq_rules
    SET updated_at = NOW()
    WHERE id = p_rule_id;

    -- Return result
    RETURN QUERY SELECT p_rule_id, v_rule.rule_name, v_passed, v_level, v_count, v_exec_ms;
END;
$$;

COMMENT ON FUNCTION app.dq_run_rule(p_rule_id integer, p_context character varying, p_correlation_id character varying, p_correlation_type character varying) IS 'Execute a single data quality rule and persist results. Returns rule_id, rule_name, passed, result_level, violation_count, execution_ms.';

-- ----------------------------------------------------------------------
-- Table: app.kita_dq_results
CREATE TABLE IF NOT EXISTS app.kita_dq_results (
    id bigint NOT NULL,
    rule_id integer NOT NULL,
    check_time timestamp with time zone DEFAULT now() NOT NULL,
    execution_ms integer,
    execution_context character varying(32) NOT NULL,
    correlation_id character varying(256),
    correlation_type character varying(32),
    passed boolean NOT NULL,
    result_level character varying(16) NOT NULL,
    violation_count bigint DEFAULT 0 NOT NULL,
    violation_pct numeric(7,4),
    sample_violations jsonb,
    error_message text,
    check_date date DEFAULT CURRENT_DATE NOT NULL
)
PARTITION BY RANGE (check_date);

COMMENT ON TABLE app.kita_dq_results IS 'Append-only audit log of all data quality check executions. Partitioned by month.';

COMMENT ON COLUMN app.kita_dq_results.execution_context IS 'How the check was triggered: pgcron, post_insert, manual, lambda, api';

COMMENT ON COLUMN app.kita_dq_results.correlation_id IS 'Links to external context: batch_id, external_ref, job_id, etc.';

COMMENT ON COLUMN app.kita_dq_results.correlation_type IS 'Type of correlation: batch, job, manual, adhoc';

COMMENT ON COLUMN app.kita_dq_results.result_level IS 'Outcome: pass, warn, fail';

COMMENT ON COLUMN app.kita_dq_results.sample_violations IS 'First 5-10 violating rows as JSONB for debugging without re-running the check';

COMMENT ON COLUMN app.kita_dq_results.error_message IS 'Error details if the check itself failed to execute';

CREATE SEQUENCE IF NOT EXISTS app.kita_data_quality_results_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

ALTER SEQUENCE app.kita_data_quality_results_id_seq OWNED BY app.kita_dq_results.id;

-- ----------------------------------------------------------------------
-- Table: app.kita_dq_rules
CREATE TABLE IF NOT EXISTS app.kita_dq_rules (
    id integer NOT NULL,
    rule_name character varying(128) NOT NULL,
    rule_group character varying(64) NOT NULL,
    target_table character varying(128),
    description text,
    check_type character varying(32) NOT NULL,
    check_sql text NOT NULL,
    check_function character varying(256),
    threshold_type character varying(16) DEFAULT 'count'::character varying,
    threshold_warn numeric,
    threshold_fail numeric,
    run_on_insert boolean DEFAULT false,
    estimated_cost character varying(16) DEFAULT 'light'::character varying,
    severity character varying(16) DEFAULT 'medium'::character varying,
    owner character varying(128),
    enabled boolean DEFAULT true,
    created_at timestamp with time zone DEFAULT now(),
    updated_at timestamp with time zone DEFAULT now()
);

COMMENT ON TABLE app.kita_dq_rules IS 'Registry of data quality rules. SQL-first with optional Python escape hatch.';

COMMENT ON COLUMN app.kita_dq_rules.rule_name IS 'Unique identifier for the rule (e.g., orders_freshness)';

COMMENT ON COLUMN app.kita_dq_rules.rule_group IS 'Logical grouping: freshness, completeness, validity, uniqueness, consistency';

COMMENT ON COLUMN app.kita_dq_rules.target_table IS 'Primary table being checked. Used for post-insert hooks.';

COMMENT ON COLUMN app.kita_dq_rules.check_type IS 'Category: freshness, completeness, validity, uniqueness, consistency';

COMMENT ON COLUMN app.kita_dq_rules.check_sql IS 'SQL query that returns rows violating the rule. Empty result = pass.';

COMMENT ON COLUMN app.kita_dq_rules.check_function IS 'Optional Python function path for complex validation (e.g., myapp.dq.checks.validate_llm_output)';

COMMENT ON COLUMN app.kita_dq_rules.threshold_type IS 'How to interpret thresholds: count (absolute) or percent (relative to table size)';

COMMENT ON COLUMN app.kita_dq_rules.threshold_warn IS 'Warning threshold. NULL = no warning level, goes straight to pass or fail.';

COMMENT ON COLUMN app.kita_dq_rules.threshold_fail IS 'Failure threshold. NULL = any violation is failure.';

COMMENT ON COLUMN app.kita_dq_rules.run_on_insert IS 'If true, rule runs as part of post-insert hooks for target_table';

COMMENT ON COLUMN app.kita_dq_rules.estimated_cost IS 'Advisory field for future runners to route light vs heavy rules';

COMMENT ON COLUMN app.kita_dq_rules.severity IS 'Business impact: low, medium, high, critical';

COMMENT ON COLUMN app.kita_dq_rules.owner IS 'Team or person responsible for this rule';

CREATE SEQUENCE IF NOT EXISTS app.kita_data_quality_rules_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

ALTER SEQUENCE app.kita_data_quality_rules_id_seq OWNED BY app.kita_dq_rules.id;

-- ----------------------------------------------------------------------
-- View: app.kita_dq_current_status
CREATE OR REPLACE VIEW app.kita_dq_current_status AS
 SELECT DISTINCT ON (r.id) r.id AS rule_id,
    r.rule_name,
    r.rule_group,
    r.target_table,
    r.check_type,
    r.severity,
    r.enabled,
    res.passed,
    res.result_level,
    res.violation_count,
    res.check_time AS last_check,
    res.execution_ms
   FROM (app.kita_dq_rules r
     LEFT JOIN app.kita_dq_results res ON ((r.id = res.rule_id)))
  WHERE (r.enabled = true)
  ORDER BY r.id, res.check_time DESC;

COMMENT ON VIEW app.kita_dq_current_status IS 'Current status of all enabled rules based on most recent check result.';

-- ----------------------------------------------------------------------
-- View: app.kita_dq_unrun_rules
CREATE OR REPLACE VIEW app.kita_dq_unrun_rules AS
 SELECT r.id AS rule_id,
    r.rule_name,
    r.rule_group,
    r.target_table,
    r.severity,
    r.created_at
   FROM (app.kita_dq_rules r
     LEFT JOIN app.kita_dq_results res ON ((r.id = res.rule_id)))
  WHERE ((r.enabled = true) AND (res.id IS NULL))
  ORDER BY r.severity DESC, r.created_at;

COMMENT ON VIEW app.kita_dq_unrun_rules IS 'List of enabled rules that have never been executed.';

ALTER TABLE ONLY app.kita_dq_results ALTER COLUMN id SET DEFAULT nextval('app.kita_data_quality_results_id_seq'::regclass);

ALTER TABLE ONLY app.kita_dq_rules ALTER COLUMN id SET DEFAULT nextval('app.kita_data_quality_rules_id_seq'::regclass);

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_data_quality_results_pkey' AND connamespace = 'app'::regnamespace) THEN
        ALTER TABLE ONLY app.kita_dq_results
    ADD CONSTRAINT kita_data_quality_results_pkey PRIMARY KEY (id, check_date);
    END IF;
END $$;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_data_quality_rules_pkey' AND connamespace = 'app'::regnamespace) THEN
        ALTER TABLE ONLY app.kita_dq_rules
    ADD CONSTRAINT kita_data_quality_rules_pkey PRIMARY KEY (id);
    END IF;
END $$;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_data_quality_rules_rule_name_key' AND connamespace = 'app'::regnamespace) THEN
        ALTER TABLE ONLY app.kita_dq_rules
    ADD CONSTRAINT kita_data_quality_rules_rule_name_key UNIQUE (rule_name);
    END IF;
END $$;

CREATE INDEX IF NOT EXISTS idx_dq_results_check_date ON ONLY app.kita_dq_results USING btree (check_date DESC);

CREATE INDEX IF NOT EXISTS idx_dq_results_correlation ON ONLY app.kita_dq_results USING btree (correlation_type, correlation_id) WHERE (correlation_id IS NOT NULL);

CREATE INDEX IF NOT EXISTS idx_dq_results_failures ON ONLY app.kita_dq_results USING btree (check_date, result_level) WHERE ((result_level)::text = ANY ((ARRAY['warn'::character varying, 'fail'::character varying])::text[]));

CREATE INDEX IF NOT EXISTS idx_dq_results_rule_time ON ONLY app.kita_dq_results USING btree (rule_id, check_time DESC);

CREATE INDEX IF NOT EXISTS idx_dq_rules_enabled ON app.kita_dq_rules USING btree (enabled, severity);

CREATE INDEX IF NOT EXISTS idx_dq_rules_group ON app.kita_dq_rules USING btree (rule_group) WHERE enabled;

CREATE INDEX IF NOT EXISTS idx_dq_rules_insert ON app.kita_dq_rules USING btree (target_table) WHERE (enabled AND run_on_insert);

CREATE INDEX IF NOT EXISTS idx_dq_rules_table ON app.kita_dq_rules USING btree (target_table) WHERE enabled;

-- --------------------------------------------------------------------------
-- Partitions for kita_dq_results (monthly on check_date). Creates the
-- current month plus the next two. Schedule this monthly (cron / pg_cron)
-- or extend the range: partitions are required before inserting rows
-- outside the covered range.
-- --------------------------------------------------------------------------
DO $$
DECLARE
    m date;
    pname text;
BEGIN
    FOR i IN 0..2 LOOP
        m := (date_trunc('month', CURRENT_DATE) + (i || ' months')::interval)::date;
        pname := 'kita_dq_results_' || to_char(m, 'YYYY_MM');
        IF NOT EXISTS (SELECT 1 FROM pg_class c
                       JOIN pg_namespace n ON n.oid = c.relnamespace
                       WHERE n.nspname = 'app' AND c.relname = pname) THEN
            EXECUTE format(
                'CREATE TABLE app.%I PARTITION OF app.kita_dq_results FOR VALUES FROM (%L) TO (%L)',
                pname, m, (m + interval '1 month')::date);
        END IF;
    END LOOP;
END $$;

-- ----------------------------------------------------------------------
-- Table: app.kita_function_log
CREATE TABLE IF NOT EXISTS app.kita_function_log (
    execution_id integer NOT NULL,
    schema_name text NOT NULL,
    function_name text NOT NULL,
    datetime_executed timestamp without time zone NOT NULL,
    user_executed text
);

CREATE SEQUENCE IF NOT EXISTS app.kita_function_log_execution_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;

ALTER SEQUENCE app.kita_function_log_execution_id_seq OWNED BY app.kita_function_log.execution_id;

ALTER TABLE ONLY app.kita_function_log ALTER COLUMN execution_id SET DEFAULT nextval('app.kita_function_log_execution_id_seq'::regclass);

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'kita_function_log_pkey' AND connamespace = 'app'::regnamespace) THEN
        ALTER TABLE ONLY app.kita_function_log
    ADD CONSTRAINT kita_function_log_pkey PRIMARY KEY (execution_id);
    END IF;
END $$;

CREATE INDEX IF NOT EXISTS idx_kita_execution_id ON app.kita_function_log USING btree (execution_id);
