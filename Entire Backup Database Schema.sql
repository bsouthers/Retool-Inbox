--
-- PostgreSQL database dump
--

-- Dumped from database version 15.13
-- Dumped by pg_dump version 16.2

-- Started on 2025-11-12 13:05:58

SET statement_timeout = 0;
SET lock_timeout = 0;
SET idle_in_transaction_session_timeout = 0;
SET client_encoding = 'UTF8';
SET standard_conforming_strings = on;
SELECT pg_catalog.set_config('search_path', '', false);
SET check_function_bodies = false;
SET xmloption = content;
SET client_min_messages = warning;
SET row_security = off;

--
-- TOC entry 5 (class 2615 OID 2200)
-- Name: public; Type: SCHEMA; Schema: -; Owner: cloudsqlsuperuser
--

-- *not* creating schema, since initdb creates it


ALTER SCHEMA public OWNER TO cloudsqlsuperuser;

--
-- TOC entry 2 (class 3079 OID 696322)
-- Name: vector; Type: EXTENSION; Schema: -; Owner: -
--

CREATE EXTENSION IF NOT EXISTS vector WITH SCHEMA public;


--
-- TOC entry 5193 (class 0 OID 0)
-- Dependencies: 2
-- Name: EXTENSION vector; Type: COMMENT; Schema: -; Owner: 
--

COMMENT ON EXTENSION vector IS 'vector data type and ivfflat and hnsw access methods';


--
-- TOC entry 557 (class 1255 OID 697063)
-- Name: generate_job_description(integer); Type: FUNCTION; Schema: public; Owner: clickup
--

CREATE FUNCTION public.generate_job_description(p_estimate_job_id integer) RETURNS text
    LANGUAGE plpgsql
    AS $_$
DECLARE
    v_template_text TEXT;
    v_result_text TEXT;
    v_option_record RECORD;
    v_color_name TEXT;
    v_lead_time_weeks INTEGER;
    v_product_category_id INTEGER;
BEGIN
    -- Get the template text and product category for this job
    SELECT dt.template_text, j.product_category_id
    INTO v_template_text, v_product_category_id
    FROM estimate_jobs ej
    JOIN jobs j ON ej.job_id = j.id
    JOIN description_templates dt ON j.product_category_id = dt.product_category_id
    WHERE ej.id = p_estimate_job_id AND dt.is_active = true;
    
    IF v_template_text IS NULL THEN
        RETURN 'No template found for this job category';
    END IF;
    
    -- Start with the template
    v_result_text := v_template_text;
    
    -- Replace placeholders with selected option values
    FOR v_option_record IN
        SELECT ot.name as option_name, ejo.selected_value
        FROM estimate_job_options ejo
        JOIN option_types ot ON ejo.option_type_id = ot.id
        WHERE ejo.estimate_job_id = p_estimate_job_id
    LOOP
        -- Handle different types of replacements
        CASE v_option_record.option_name
            WHEN 'color' THEN
                -- Get color name from color table if it's an ID, otherwise use the value directly
                IF v_option_record.selected_value ~ '^\d+$' THEN
                    SELECT concrete_color INTO v_color_name
                    FROM color WHERE id = v_option_record.selected_value::INTEGER;
                    v_result_text := REPLACE(v_result_text, '{color}', COALESCE(v_color_name, v_option_record.selected_value));
                ELSE
                    v_result_text := REPLACE(v_result_text, '{color}', v_option_record.selected_value);
                END IF;
            
            WHEN 'lead_time' THEN
                -- Format lead time as "X-(X+1) weeks"
                IF v_option_record.selected_value ~ '^\d+$' THEN
                    v_lead_time_weeks := v_option_record.selected_value::INTEGER;
                    v_result_text := REPLACE(v_result_text, '{lead_time}', 
                        v_lead_time_weeks || '-' || (v_lead_time_weeks + 1) || ' weeks');
                ELSE
                    v_result_text := REPLACE(v_result_text, '{lead_time}', v_option_record.selected_value);
                END IF;
            
            WHEN 'dimensions' THEN
                -- Handle fire pit dimensions formatting
                v_result_text := REPLACE(v_result_text, '{fire_pit_dimensions_text}', v_option_record.selected_value);
                
            WHEN 'delivery' THEN
                -- Generate delivery text based on selection
                IF v_option_record.selected_value = 'delivery' THEN
                    v_result_text := REPLACE(v_result_text, '{delivery_type_text}', 'Delivery included.');
                ELSIF v_option_record.selected_value = 'pickup' THEN
                    v_result_text := REPLACE(v_result_text, '{delivery_type_text}', 'Customer pickup.');
                ELSE
                    v_result_text := REPLACE(v_result_text, '{delivery_type_text}', v_option_record.selected_value);
                END IF;
                
            WHEN 'installation' THEN
                -- Generate installation text based on selection
                IF v_option_record.selected_value = 'included' THEN
                    v_result_text := REPLACE(v_result_text, '{installation_text}', 'Installation included.');
                ELSIF v_option_record.selected_value = 'not_included' THEN
                    v_result_text := REPLACE(v_result_text, '{installation_text}', 'Installation not included.');
                ELSE
                    v_result_text := REPLACE(v_result_text, '{installation_text}', v_option_record.selected_value);
                END IF;
                
            WHEN 'product_type' THEN
                -- Direct replacement for product type
                v_result_text := REPLACE(v_result_text, '{product_type}', v_option_record.selected_value);
                
            ELSE
                -- Direct replacement for other options using the option name as placeholder
                v_result_text := REPLACE(v_result_text, '{' || v_option_record.option_name || '}', 
                    v_option_record.selected_value);
        END CASE;
    END LOOP;
    
    RETURN v_result_text;
END;
$_$;


ALTER FUNCTION public.generate_job_description(p_estimate_job_id integer) OWNER TO clickup;

--
-- TOC entry 468 (class 1255 OID 167380)
-- Name: get_task_time_allocation_summary(integer); Type: FUNCTION; Schema: public; Owner: clickup
--

CREATE FUNCTION public.get_task_time_allocation_summary(p_task_id integer) RETURNS TABLE(task_id integer, task_name text, time_estimate_hours numeric, time_spent_hours numeric, remaining_hours numeric, employee_id integer, employee_name text, allocated_hours numeric, is_manual boolean)
    LANGUAGE plpgsql
    AS $$
BEGIN
    RETURN QUERY
    SELECT 
        t.id AS task_id,
        t.clickup_task_id AS task_name,
        (t.time_estimate_seconds / 3600.0)::NUMERIC(10,2) AS time_estimate_hours,
        (COALESCE(tl.time_spent, 0) / 3600.0)::NUMERIC(10,2) AS time_spent_hours,
        ((t.time_estimate_seconds - COALESCE(tl.time_spent, 0)) / 3600.0)::NUMERIC(10,2) AS remaining_hours,
        p.employee_id,
        p.first_name || ' ' || p.last_name AS employee_name,
        (tta.allocated_time / 3600.0)::NUMERIC(10,2) AS allocated_hours,
        tta.is_manual
    FROM 
        public.tasks t
    JOIN 
        public.task_assignments ta ON t.id = ta.task_id
    JOIN 
        public.people p ON ta.employee_id = p.employee_id
    LEFT JOIN 
        public.task_time_allocation tta ON t.id = tta.task_id AND p.employee_id = tta.employee_id
    LEFT JOIN (
        SELECT 
            task_id, 
            SUM(EXTRACT(EPOCH FROM (end_time - start_time))::INTEGER) AS time_spent
        FROM 
            public.time_logs
        WHERE 
            end_time IS NOT NULL
        GROUP BY 
            task_id
    ) tl ON t.id = tl.task_id
    WHERE 
        t.id = p_task_id
    ORDER BY 
        p.employee_id;
END;
$$;


ALTER FUNCTION public.get_task_time_allocation_summary(p_task_id integer) OWNER TO clickup;

--
-- TOC entry 420 (class 1255 OID 148624)
-- Name: log_project_name_change(); Type: FUNCTION; Schema: public; Owner: clickup
--

CREATE FUNCTION public.log_project_name_change() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
    IF NEW.name IS DISTINCT FROM OLD.name THEN
        INSERT INTO public.project_name_history (project_id, old_name, changed_at)
        VALUES (OLD.id, OLD.name, now());
    END IF;
    RETURN NEW;
END;
$$;


ALTER FUNCTION public.log_project_name_change() OWNER TO clickup;

--
-- TOC entry 425 (class 1255 OID 152069)
-- Name: log_task_completion(); Type: FUNCTION; Schema: public; Owner: clickup
--

CREATE FUNCTION public.log_task_completion() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
    -- If status is changing to 1 (complete) and it wasn't 1 before
    IF NEW.status_id = 1 AND (OLD.status_id IS NULL OR OLD.status_id != 1) THEN
        -- Set closed_at to current timestamp
        NEW.closed_at = now();
    -- If status is changing from 1 to something else
    ELSIF OLD.status_id = 1 AND NEW.status_id != 1 THEN
        -- Clear the closed_at timestamp
        NEW.closed_at = NULL;
    END IF;
    RETURN NEW;
END;
$$;


ALTER FUNCTION public.log_task_completion() OWNER TO clickup;

--
-- TOC entry 467 (class 1255 OID 167379)
-- Name: refresh_time_allocations(integer); Type: PROCEDURE; Schema: public; Owner: clickup
--

CREATE PROCEDURE public.refresh_time_allocations(IN p_user_id integer)
    LANGUAGE plpgsql
    AS $$
BEGIN
    PERFORM public.update_task_time_allocation(p_user_id);
END;
$$;


ALTER PROCEDURE public.refresh_time_allocations(IN p_user_id integer) OWNER TO clickup;

--
-- TOC entry 466 (class 1255 OID 167378)
-- Name: set_manual_time_allocation(integer, jsonb, integer); Type: FUNCTION; Schema: public; Owner: clickup
--

CREATE FUNCTION public.set_manual_time_allocation(p_task_id integer, p_employee_allocations jsonb, p_user_id integer) RETURNS TABLE(success boolean, message text)
    LANGUAGE plpgsql
    AS $$
DECLARE
    v_remaining_time INTEGER;
    v_total_allocated INTEGER := 0;
    v_employee_count INTEGER;
    v_employee_exists BOOLEAN;
    v_hours_in_seconds INTEGER;
    v_employee JSONB;
    v_employee_id INTEGER;
    v_assigned_employees INTEGER[];
    v_employee_names TEXT[];
    v_employee_ids INTEGER[] := ARRAY[]::INTEGER[];
BEGIN
    -- Calculate remaining time on task
    SELECT 
        COALESCE(t.time_estimate_seconds, 0) - COALESCE(SUM(EXTRACT(EPOCH FROM (tl.end_time - tl.start_time))::INTEGER), 0)
    INTO v_remaining_time
    FROM 
        public.tasks t
    LEFT JOIN 
        public.time_logs tl ON t.id = tl.task_id AND tl.end_time IS NOT NULL
    WHERE 
        t.id = p_task_id
    GROUP BY 
        t.id, t.time_estimate_seconds;
    
    -- Get assigned employees for this task
    SELECT 
        ARRAY_AGG(employee_id),
        ARRAY_AGG(p.first_name || ' ' || p.last_name)
    INTO 
        v_assigned_employees,
        v_employee_names
    FROM 
        public.task_assignments ta
    JOIN
        public.people p ON ta.employee_id = p.employee_id
    WHERE 
        ta.task_id = p_task_id;
        
    -- Count how many employees are assigned to the task
    v_employee_count := array_length(v_assigned_employees, 1);
    
    -- If no employees assigned, return error
    IF v_employee_count IS NULL OR v_employee_count = 0 THEN
        RETURN QUERY SELECT FALSE, 'No employees assigned to this task';
        RETURN;
    END IF;
    
    -- Validate all employees in the input JSON are assigned to the task
    -- Also calculate total allocated time
    -- Also build array of employee IDs for later use
    FOR i IN 0..jsonb_array_length(p_employee_allocations)-1 LOOP
        v_employee := p_employee_allocations->i;
        v_employee_id := (v_employee->>'employee_id')::INTEGER;
        
        -- Add to employee ID array
        v_employee_ids := array_append(v_employee_ids, v_employee_id);
        
        -- Check if employee is assigned to this task
        v_employee_exists := v_employee_id = ANY(v_assigned_employees);
        
        IF NOT v_employee_exists THEN
            RETURN QUERY SELECT FALSE, 'Employee ID ' || v_employee_id::TEXT || ' is not assigned to this task. Assigned employees: ' || 
                array_to_string(v_employee_names, ', ');
            RETURN;
        END IF;
        
        -- Validate hours are not negative
        IF (v_employee->>'hours')::NUMERIC < 0 THEN
            RETURN QUERY SELECT FALSE, 'Hours cannot be negative for employee ID ' || v_employee_id::TEXT;
            RETURN;
        END IF;
        
        -- Convert hours to seconds and add to total
        v_hours_in_seconds := (v_employee->>'hours')::NUMERIC * 3600;
        v_total_allocated := v_total_allocated + v_hours_in_seconds;
    END LOOP;
    
    -- Validate total allocation is within a small tolerance of the remaining time
    IF ABS(v_total_allocated - v_remaining_time) > 5 THEN
        RETURN QUERY SELECT FALSE, 'Total allocated time (' || (v_total_allocated/3600.0)::TEXT || 
            ' hours) does not match remaining time on task (' || (v_remaining_time/3600.0)::TEXT || ' hours)';
        RETURN;
    END IF;
    
    -- Delete only the allocations for employees specified in the input JSON
    DELETE FROM public.task_time_allocation
    WHERE task_id = p_task_id AND employee_id = ANY(v_employee_ids);
    
    -- Insert new manual allocations
    FOR i IN 0..jsonb_array_length(p_employee_allocations)-1 LOOP
        v_employee := p_employee_allocations->i;
        v_employee_id := (v_employee->>'employee_id')::INTEGER;
        v_hours_in_seconds := (v_employee->>'hours')::NUMERIC * 3600;
        
        INSERT INTO public.task_time_allocation(
            task_id, 
            employee_id, 
            allocated_time, 
            is_manual, 
            calculated_at, 
            created_by_user_id, 
            modified_by_user_id
        ) VALUES (
            p_task_id,
            v_employee_id,
            v_hours_in_seconds,
            TRUE,
            now(),
            p_user_id,
            p_user_id
        );
    END LOOP;
    
    -- Return success
    RETURN QUERY SELECT TRUE, 'Manual time allocation completed successfully';
END;
$$;


ALTER FUNCTION public.set_manual_time_allocation(p_task_id integer, p_employee_allocations jsonb, p_user_id integer) OWNER TO clickup;

--
-- TOC entry 469 (class 1255 OID 167381)
-- Name: trigger_update_time_allocation(); Type: FUNCTION; Schema: public; Owner: clickup
--

CREATE FUNCTION public.trigger_update_time_allocation() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
DECLARE
    v_user_id INTEGER;
BEGIN
    -- Try to get current user ID from context
    BEGIN
        SELECT p.employee_id INTO v_user_id
        FROM public.current_user_context cuc
        JOIN public.people p ON cuc.user_email = p.email
        ORDER BY cuc.created_at DESC
        LIMIT 1;
    EXCEPTION
        WHEN OTHERS THEN
            v_user_id := NULL;
    END;
    
    -- Call the function to update allocations
    PERFORM public.update_task_time_allocation(v_user_id);
    
    RETURN NULL;
END;
$$;


ALTER FUNCTION public.trigger_update_time_allocation() OWNER TO clickup;

--
-- TOC entry 441 (class 1255 OID 562041)
-- Name: update_estimates_timestamp(); Type: FUNCTION; Schema: public; Owner: clickup
--

CREATE FUNCTION public.update_estimates_timestamp() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
    NEW.modified_at = now();
    RETURN NEW;
END;
$$;


ALTER FUNCTION public.update_estimates_timestamp() OWNER TO clickup;

--
-- TOC entry 442 (class 1255 OID 649412)
-- Name: update_media_files_timestamp(); Type: FUNCTION; Schema: public; Owner: clickup
--

CREATE FUNCTION public.update_media_files_timestamp() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
    NEW.modified_at = now();
    RETURN NEW;
END;
$$;


ALTER FUNCTION public.update_media_files_timestamp() OWNER TO clickup;

--
-- TOC entry 422 (class 1255 OID 148950)
-- Name: update_supplies_timestamp(); Type: FUNCTION; Schema: public; Owner: clickup
--

CREATE FUNCTION public.update_supplies_timestamp() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
    NEW.last_updated = now();
    RETURN NEW;
END;
$$;


ALTER FUNCTION public.update_supplies_timestamp() OWNER TO clickup;

--
-- TOC entry 465 (class 1255 OID 167377)
-- Name: update_task_time_allocation(integer); Type: FUNCTION; Schema: public; Owner: clickup
--

CREATE FUNCTION public.update_task_time_allocation(p_user_id integer) RETURNS void
    LANGUAGE plpgsql
    AS $$
BEGIN
    -- Delete only automatic allocations, preserving manual adjustments
    DELETE FROM public.task_time_allocation 
    WHERE is_manual = FALSE
    AND task_id IN (
        SELECT t.id 
        FROM public.tasks t
        WHERE t.task_open = true 
        AND t.time_estimate_seconds IS NOT NULL
    );
    
    -- Get list of tasks that need allocation calculations
    WITH task_data AS (
        SELECT 
            t.id AS task_id,
            COALESCE(t.time_estimate_seconds, 0) - COALESCE(tl.time_spent_seconds, 0) AS remaining_time,
            COUNT(ta.employee_id) AS employee_count,
            COALESCE(SUM(CASE WHEN tta.is_manual THEN tta.allocated_time ELSE 0 END), 0) AS manual_allocated_time,
            ARRAY_AGG(ta.employee_id) AS employee_ids,
            -- Count how many employees already have manual allocations
            COUNT(CASE WHEN tta.is_manual THEN tta.employee_id END) AS manual_employee_count
        FROM 
            public.tasks t
        JOIN 
            public.task_assignments ta ON t.id = ta.task_id
        LEFT JOIN (
            -- Calculate total time spent on each task
            SELECT 
                task_id, 
                SUM(EXTRACT(EPOCH FROM (end_time - start_time))::INTEGER) AS time_spent_seconds
            FROM 
                public.time_logs
            WHERE 
                end_time IS NOT NULL
            GROUP BY 
                task_id
        ) tl ON t.id = tl.task_id
        LEFT JOIN
            public.task_time_allocation tta ON t.id = tta.task_id AND ta.employee_id = tta.employee_id
        WHERE 
            t.task_open = true 
        AND 
            t.time_estimate_seconds IS NOT NULL
        GROUP BY 
            t.id, t.time_estimate_seconds, tl.time_spent_seconds
    )
    
    -- Insert new allocations
    INSERT INTO public.task_time_allocation 
        (task_id, employee_id, allocated_time, calculated_at, created_by_user_id, modified_by_user_id, is_manual)
    SELECT 
        ta.task_id,
        ta.employee_id,
        -- Calculate remaining time (after accounting for manual allocations) divided by number of remaining employees
        CASE 
            WHEN td.employee_count - td.manual_employee_count > 0 
            THEN FLOOR((td.remaining_time - td.manual_allocated_time) / 
                 (td.employee_count - td.manual_employee_count))::INTEGER
            ELSE 0
        END AS allocated_time,
        now() AS calculated_at,
        p_user_id AS created_by_user_id,
        p_user_id AS modified_by_user_id,
        FALSE AS is_manual
    FROM 
        public.task_assignments ta
    JOIN 
        task_data td ON ta.task_id = td.task_id
    LEFT JOIN
        public.task_time_allocation tta ON ta.task_id = tta.task_id AND ta.employee_id = tta.employee_id
    WHERE
        tta.id IS NULL OR tta.is_manual = FALSE;
        
    -- Handle edge case where allocated_time might be negative
    UPDATE public.task_time_allocation
    SET allocated_time = 0,
        modified_by_user_id = p_user_id,
        modified_at = now()
    WHERE allocated_time < 0 AND is_manual = FALSE;
END;
$$;


ALTER FUNCTION public.update_task_time_allocation(p_user_id integer) OWNER TO clickup;

--
-- TOC entry 464 (class 1255 OID 167376)
-- Name: validate_task_allocations(integer); Type: FUNCTION; Schema: public; Owner: clickup
--

CREATE FUNCTION public.validate_task_allocations(p_task_id integer) RETURNS TABLE(is_valid boolean, message text, expected_hours numeric, allocated_hours numeric)
    LANGUAGE plpgsql
    AS $$
DECLARE
    v_remaining_seconds INTEGER;
    v_allocated_seconds INTEGER;
BEGIN
    -- Get remaining time
    SELECT 
        COALESCE(t.time_estimate_seconds, 0) - COALESCE(SUM(EXTRACT(EPOCH FROM (tl.end_time - tl.start_time))::INTEGER), 0)
    INTO v_remaining_seconds
    FROM 
        public.tasks t
    LEFT JOIN 
        public.time_logs tl ON t.id = tl.task_id AND tl.end_time IS NOT NULL
    WHERE 
        t.id = p_task_id
    GROUP BY 
        t.id, t.time_estimate_seconds;
    
    -- Get allocated time
    SELECT COALESCE(SUM(allocated_time), 0)
    INTO v_allocated_seconds
    FROM public.task_time_allocation
    WHERE task_id = p_task_id;
    
    -- Determine if allocation is valid with a small tolerance for rounding errors
    IF ABS(v_remaining_seconds - v_allocated_seconds) <= 5 THEN
        RETURN QUERY SELECT 
            TRUE, 
            'Task allocations are valid', 
            (v_remaining_seconds / 3600.0)::NUMERIC(10,2), 
            (v_allocated_seconds / 3600.0)::NUMERIC(10,2);
    ELSE
        RETURN QUERY SELECT 
            FALSE, 
            'Task allocations do not match remaining time', 
            (v_remaining_seconds / 3600.0)::NUMERIC(10,2), 
            (v_allocated_seconds / 3600.0)::NUMERIC(10,2);
    END IF;
END;
$$;


ALTER FUNCTION public.validate_task_allocations(p_task_id integer) OWNER TO clickup;

SET default_tablespace = '';

SET default_table_access_method = heap;

--
-- TOC entry 271 (class 1259 OID 16467)
-- Name: Timelog; Type: TABLE; Schema: public; Owner: clickup
--

CREATE TABLE public."Timelog" (
    "Task Name" text,
    "Task ID" text,
    "Team Member" text,
    "Start Time" timestamp without time zone,
    "End Time" timestamp without time zone,
    "Time Entry ID" text NOT NULL,
    time_spent bigint,
    id integer NOT NULL,
    parent_task_id character varying,
    list_id bigint
);


ALTER TABLE public."Timelog" OWNER TO clickup;

--
-- TOC entry 274 (class 1259 OID 145740)
-- Name: Timelog_id_seq; Type: SEQUENCE; Schema: public; Owner: clickup
--

CREATE SEQUENCE public."Timelog_id_seq"
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public."Timelog_id_seq" OWNER TO clickup;

--
-- TOC entry 5207 (class 0 OID 0)
-- Dependencies: 274
-- Name: Timelog_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: clickup
--

ALTER SEQUENCE public."Timelog_id_seq" OWNED BY public."Timelog".id;


--
-- TOC entry 360 (class 1259 OID 580395)
-- Name: actions; Type: TABLE; Schema: public; Owner: clickup
--

CREATE TABLE public.actions (
    id integer NOT NULL,
    name text NOT NULL,
    description text,
    created_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP,
    modified_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP,
    created_by_user_id integer,
    modified_by_user_id integer
);


ALTER TABLE public.actions OWNER TO clickup;

--
-- TOC entry 5209 (class 0 OID 0)
-- Dependencies: 360
-- Name: TABLE actions; Type: COMMENT; Schema: public; Owner: clickup
--

COMMENT ON TABLE public.actions IS 'Stores template action items that can be associated with product categories';


--
-- TOC entry 359 (class 1259 OID 580394)
-- Name: actions_id_seq; Type: SEQUENCE; Schema: public; Owner: clickup
--

ALTER TABLE public.actions ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.actions_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- TOC entry 276 (class 1259 OID 145854)
-- Name: addresses; Type: TABLE; Schema: public; Owner: clickup
--

CREATE TABLE public.addresses (
    id integer NOT NULL,
    zip_code text,
    google_address_id text,
    google_map_link text,
    address text,
    created_by_user_id integer,
    modified_by_user_id integer
);


ALTER TABLE public.addresses OWNER TO clickup;

--
-- TOC entry 277 (class 1259 OID 145857)
-- Name: address_id_seq; Type: SEQUENCE; Schema: public; Owner: clickup
--

CREATE SEQUENCE public.address_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.address_id_seq OWNER TO clickup;

--
-- TOC entry 5213 (class 0 OID 0)
-- Dependencies: 277
-- Name: address_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: clickup
--

ALTER SEQUENCE public.address_id_seq OWNED BY public.addresses.id;


--
-- TOC entry 369 (class 1259 OID 611719)
-- Name: app_versions; Type: TABLE; Schema: public; Owner: clickup
--

CREATE TABLE public.app_versions (
    id integer NOT NULL,
    app_name text NOT NULL,
    current_version text NOT NULL,
    updated_at timestamp without time zone DEFAULT now()
);


ALTER TABLE public.app_versions OWNER TO clickup;

--
-- TOC entry 368 (class 1259 OID 611718)
-- Name: app_versions_id_seq; Type: SEQUENCE; Schema: public; Owner: clickup
--

CREATE SEQUENCE public.app_versions_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.app_versions_id_seq OWNER TO clickup;

--
-- TOC entry 5216 (class 0 OID 0)
-- Dependencies: 368
-- Name: app_versions_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: clickup
--

ALTER SEQUENCE public.app_versions_id_seq OWNED BY public.app_versions.id;


--
-- TOC entry 339 (class 1259 OID 152201)
-- Name: audit_logs; Type: TABLE; Schema: public; Owner: clickup
--

CREATE TABLE public.audit_logs (
    log_id integer NOT NULL,
    table_name character varying(255) NOT NULL,
    record_id integer NOT NULL,
    operation character varying(20) NOT NULL,
    changed_fields jsonb,
    changed_by_user_id integer,
    changed_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP
);


ALTER TABLE public.audit_logs OWNER TO clickup;

--
-- TOC entry 341 (class 1259 OID 152272)
-- Name: audit_logs_backup; Type: TABLE; Schema: public; Owner: clickup
--

CREATE TABLE public.audit_logs_backup (
    log_id integer,
    table_name character varying(255),
    record_id integer,
    operation character varying(20),
    changed_fields jsonb,
    changed_by_user_id integer,
    changed_at timestamp without time zone
);


ALTER TABLE public.audit_logs_backup OWNER TO clickup;

--
-- TOC entry 338 (class 1259 OID 152200)
-- Name: audit_logs_log_id_seq; Type: SEQUENCE; Schema: public; Owner: clickup
--

CREATE SEQUENCE public.audit_logs_log_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.audit_logs_log_id_seq OWNER TO clickup;

--
-- TOC entry 5220 (class 0 OID 0)
-- Dependencies: 338
-- Name: audit_logs_log_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: clickup
--

ALTER SEQUENCE public.audit_logs_log_id_seq OWNED BY public.audit_logs.log_id;


--
-- TOC entry 323 (class 1259 OID 148874)
-- Name: bid_materials; Type: TABLE; Schema: public; Owner: clickup
--

CREATE TABLE public.bid_materials (
    id integer NOT NULL,
    job_id integer NOT NULL,
    supply_id integer NOT NULL,
    quantity numeric(10,2) DEFAULT 0,
    created_at timestamp without time zone DEFAULT now(),
    updated_at timestamp without time zone DEFAULT now(),
    custom_price numeric(12,2),
    created_by_user_id integer,
    modified_by_user_id integer,
    modified_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP,
    supply_price_at_bid numeric(10,2)
);


ALTER TABLE public.bid_materials OWNER TO clickup;

--
-- TOC entry 322 (class 1259 OID 148873)
-- Name: bid_materials_id_seq; Type: SEQUENCE; Schema: public; Owner: clickup
--

CREATE SEQUENCE public.bid_materials_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.bid_materials_id_seq OWNER TO clickup;

--
-- TOC entry 5223 (class 0 OID 0)
-- Dependencies: 322
-- Name: bid_materials_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: clickup
--

ALTER SEQUENCE public.bid_materials_id_seq OWNED BY public.bid_materials.id;


--
-- TOC entry 333 (class 1259 OID 149085)
-- Name: bid_time_estimates; Type: TABLE; Schema: public; Owner: clickup
--

CREATE TABLE public.bid_time_estimates (
    id integer NOT NULL,
    job_id integer NOT NULL,
    template_hours numeric(10,2),
    mold_hours numeric(10,2),
    pour_hours numeric(10,2),
    demold_hours numeric(10,2),
    process_hours numeric(10,2),
    seal_hours numeric(10,2),
    install_hours numeric(10,2),
    cnc_hours numeric(10,2),
    cad_hours numeric(10,2),
    created_by_user_id integer,
    modified_by_user_id integer,
    created_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP,
    modified_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP,
    misc_hours numeric(10,2),
    break_even_rate numeric(10,2),
    margin numeric(10,2)
);


ALTER TABLE public.bid_time_estimates OWNER TO clickup;

--
-- TOC entry 5225 (class 0 OID 0)
-- Dependencies: 333
-- Name: COLUMN bid_time_estimates.break_even_rate; Type: COMMENT; Schema: public; Owner: clickup
--

COMMENT ON COLUMN public.bid_time_estimates.break_even_rate IS 'Break-even rate for the time estimate';


--
-- TOC entry 5226 (class 0 OID 0)
-- Dependencies: 333
-- Name: COLUMN bid_time_estimates.margin; Type: COMMENT; Schema: public; Owner: clickup
--

COMMENT ON COLUMN public.bid_time_estimates.margin IS 'Margin for the time estimate';


--
-- TOC entry 332 (class 1259 OID 149084)
-- Name: bid_time_estimates_id_seq; Type: SEQUENCE; Schema: public; Owner: clickup
--

CREATE SEQUENCE public.bid_time_estimates_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.bid_time_estimates_id_seq OWNER TO clickup;

--
-- TOC entry 5228 (class 0 OID 0)
-- Dependencies: 332
-- Name: bid_time_estimates_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: clickup
--

ALTER SEQUENCE public.bid_time_estimates_id_seq OWNED BY public.bid_time_estimates.id;


--
-- TOC entry 343 (class 1259 OID 152545)
-- Name: break_even_rates; Type: TABLE; Schema: public; Owner: clickup
--

CREATE TABLE public.break_even_rates (
    id integer NOT NULL,
    rate_month date NOT NULL,
    hourly_rate numeric(10,2) NOT NULL,
    notes text,
    created_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP,
    created_by_user_id integer,
    modified_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP,
    modified_by_user_id integer,
    CONSTRAINT rate_month_first_day CHECK ((rate_month = date_trunc('month'::text, (rate_month)::timestamp with time zone)))
);


ALTER TABLE public.break_even_rates OWNER TO clickup;

--
-- TOC entry 5230 (class 0 OID 0)
-- Dependencies: 343
-- Name: TABLE break_even_rates; Type: COMMENT; Schema: public; Owner: clickup
--

COMMENT ON TABLE public.break_even_rates IS 'Stores monthly break-even rates for financial calculations';


--
-- TOC entry 5231 (class 0 OID 0)
-- Dependencies: 343
-- Name: COLUMN break_even_rates.rate_month; Type: COMMENT; Schema: public; Owner: clickup
--

COMMENT ON COLUMN public.break_even_rates.rate_month IS 'First day of the month for which this rate applies';


--
-- TOC entry 5232 (class 0 OID 0)
-- Dependencies: 343
-- Name: COLUMN break_even_rates.hourly_rate; Type: COMMENT; Schema: public; Owner: clickup
--

COMMENT ON COLUMN public.break_even_rates.hourly_rate IS 'Break-even rate in dollars per hour';


--
-- TOC entry 342 (class 1259 OID 152544)
-- Name: break_even_rates_id_seq; Type: SEQUENCE; Schema: public; Owner: clickup
--

ALTER TABLE public.break_even_rates ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.break_even_rates_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- TOC entry 365 (class 1259 OID 580701)
-- Name: call_events; Type: TABLE; Schema: public; Owner: clickup
--

CREATE TABLE public.call_events (
    conversation_space_id uuid NOT NULL,
    account_key bigint,
    call_created timestamp with time zone,
    call_answered timestamp with time zone,
    call_ended timestamp with time zone,
    direction text,
    caller_name text,
    caller_number text,
    caller_outcome text,
    raw_json jsonb,
    transcript_text text,
    transcript_json jsonb
);


ALTER TABLE public.call_events OWNER TO clickup;

--
-- TOC entry 304 (class 1259 OID 146041)
-- Name: color; Type: TABLE; Schema: public; Owner: clickup
--

CREATE TABLE public.color (
    id integer NOT NULL,
    concrete_color character varying(255) NOT NULL,
    created_by_user_id integer,
    modified_by_user_id integer
);


ALTER TABLE public.color OWNER TO clickup;

--
-- TOC entry 303 (class 1259 OID 146040)
-- Name: color_id_seq; Type: SEQUENCE; Schema: public; Owner: clickup
--

CREATE SEQUENCE public.color_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.color_id_seq OWNER TO clickup;

--
-- TOC entry 5237 (class 0 OID 0)
-- Dependencies: 303
-- Name: color_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: clickup
--

ALTER SEQUENCE public.color_id_seq OWNED BY public.color.id;


--
-- TOC entry 354 (class 1259 OID 580301)
-- Name: contact_type; Type: TABLE; Schema: public; Owner: clickup
--

CREATE TABLE public.contact_type (
    id integer NOT NULL,
    contact_type_name character varying(255) NOT NULL,
    created_by_user_id integer,
    modified_by_user_id integer,
    created_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP,
    modified_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP
);


ALTER TABLE public.contact_type OWNER TO clickup;

--
-- TOC entry 5239 (class 0 OID 0)
-- Dependencies: 354
-- Name: TABLE contact_type; Type: COMMENT; Schema: public; Owner: clickup
--

COMMENT ON TABLE public.contact_type IS 'Types of contacts for categorization';


--
-- TOC entry 353 (class 1259 OID 580300)
-- Name: contact_type_id_seq; Type: SEQUENCE; Schema: public; Owner: clickup
--

ALTER TABLE public.contact_type ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.contact_type_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- TOC entry 356 (class 1259 OID 580319)
-- Name: contacts; Type: TABLE; Schema: public; Owner: clickup
--

CREATE TABLE public.contacts (
    id integer NOT NULL,
    name text NOT NULL,
    company_id integer,
    phone text,
    email text,
    contact_type_id integer,
    created_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP,
    modified_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP,
    created_by_user_id integer,
    modified_by_user_id integer,
    needs_review boolean DEFAULT false
);


ALTER TABLE public.contacts OWNER TO clickup;

--
-- TOC entry 5242 (class 0 OID 0)
-- Dependencies: 356
-- Name: TABLE contacts; Type: COMMENT; Schema: public; Owner: clickup
--

COMMENT ON TABLE public.contacts IS 'Stores contact information for individuals associated with companies';


--
-- TOC entry 355 (class 1259 OID 580318)
-- Name: contacts_id_seq; Type: SEQUENCE; Schema: public; Owner: clickup
--

ALTER TABLE public.contacts ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.contacts_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- TOC entry 340 (class 1259 OID 152217)
-- Name: current_user_context; Type: TABLE; Schema: public; Owner: clickup
--

CREATE TABLE public.current_user_context (
    session_id text NOT NULL,
    user_email text,
    created_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP
);


ALTER TABLE public.current_user_context OWNER TO clickup;

--
-- TOC entry 284 (class 1259 OID 145911)
-- Name: customer_type; Type: TABLE; Schema: public; Owner: clickup
--

CREATE TABLE public.customer_type (
    id integer NOT NULL,
    customer_type character varying(255) NOT NULL,
    created_by_user_id integer,
    modified_by_user_id integer
);


ALTER TABLE public.customer_type OWNER TO clickup;

--
-- TOC entry 398 (class 1259 OID 696878)
-- Name: description_templates; Type: TABLE; Schema: public; Owner: clickup
--

CREATE TABLE public.description_templates (
    id integer NOT NULL,
    product_category_id integer NOT NULL,
    template_name character varying(255) NOT NULL,
    template_text text NOT NULL,
    is_active boolean DEFAULT true,
    created_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP,
    modified_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP,
    created_by_user_id integer,
    modified_by_user_id integer
);


ALTER TABLE public.description_templates OWNER TO clickup;

--
-- TOC entry 397 (class 1259 OID 696877)
-- Name: description_templates_id_seq; Type: SEQUENCE; Schema: public; Owner: clickup
--

ALTER TABLE public.description_templates ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.description_templates_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- TOC entry 396 (class 1259 OID 696664)
-- Name: doc_chunks; Type: TABLE; Schema: public; Owner: clickup
--

CREATE TABLE public.doc_chunks (
    id bigint NOT NULL,
    file_id text NOT NULL,
    chunk_no integer NOT NULL,
    content text NOT NULL,
    n_tokens integer NOT NULL,
    embedding public.vector(1536),
    created_at timestamp with time zone DEFAULT now()
);


ALTER TABLE public.doc_chunks OWNER TO clickup;

--
-- TOC entry 395 (class 1259 OID 696663)
-- Name: doc_chunks_id_seq; Type: SEQUENCE; Schema: public; Owner: clickup
--

CREATE SEQUENCE public.doc_chunks_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.doc_chunks_id_seq OWNER TO clickup;

--
-- TOC entry 5250 (class 0 OID 0)
-- Dependencies: 395
-- Name: doc_chunks_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: clickup
--

ALTER SEQUENCE public.doc_chunks_id_seq OWNED BY public.doc_chunks.id;


--
-- TOC entry 310 (class 1259 OID 146175)
-- Name: email_archive; Type: TABLE; Schema: public; Owner: clickup
--

CREATE TABLE public.email_archive (
    date timestamp without time zone,
    thread_id character varying,
    subject character varying,
    text_content text,
    sender character varying,
    recipient text,
    cc text,
    bcc text,
    in_reply_to character varying,
    uid character varying(255),
    project_id integer,
    created_by_user_id integer,
    modified_by_user_id integer,
    id integer NOT NULL,
    classification text,
    review_needed boolean DEFAULT false,
    processed boolean DEFAULT false,
    assignment_method character varying(50),
    human_reviewed boolean DEFAULT false,
    confidence_score integer DEFAULT 50,
    review_priority integer DEFAULT 50,
    assignment_source character varying(100) DEFAULT 'unknown'::character varying,
    html_content text,
    message_id text,
    recipients text,
    body text,
    body_clean text,
    date_ts timestamp with time zone,
    x_original_to text,
    delivered_to text,
    CONSTRAINT email_archive_confidence_score_check CHECK (((confidence_score >= 0) AND (confidence_score <= 100))),
    CONSTRAINT email_archive_review_priority_check CHECK (((review_priority >= 1) AND (review_priority <= 100)))
);


ALTER TABLE public.email_archive OWNER TO clickup;

--
-- TOC entry 367 (class 1259 OID 581740)
-- Name: email_archive_id_seq; Type: SEQUENCE; Schema: public; Owner: clickup
--

CREATE SEQUENCE public.email_archive_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.email_archive_id_seq OWNER TO clickup;

--
-- TOC entry 5253 (class 0 OID 0)
-- Dependencies: 367
-- Name: email_archive_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: clickup
--

ALTER SEQUENCE public.email_archive_id_seq OWNED BY public.email_archive.id;


--
-- TOC entry 371 (class 1259 OID 642480)
-- Name: email_exclusion_rules; Type: TABLE; Schema: public; Owner: clickup
--

CREATE TABLE public.email_exclusion_rules (
    id integer NOT NULL,
    rule_type character varying(50) NOT NULL,
    rule_value text NOT NULL,
    description text,
    created_at timestamp without time zone DEFAULT now(),
    created_by_user_id integer,
    is_active boolean DEFAULT true
);


ALTER TABLE public.email_exclusion_rules OWNER TO clickup;

--
-- TOC entry 370 (class 1259 OID 642479)
-- Name: email_exclusion_rules_id_seq; Type: SEQUENCE; Schema: public; Owner: clickup
--

CREATE SEQUENCE public.email_exclusion_rules_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.email_exclusion_rules_id_seq OWNER TO clickup;

--
-- TOC entry 5256 (class 0 OID 0)
-- Dependencies: 370
-- Name: email_exclusion_rules_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: clickup
--

ALTER SEQUENCE public.email_exclusion_rules_id_seq OWNED BY public.email_exclusion_rules.id;


--
-- TOC entry 408 (class 1259 OID 711109)
-- Name: email_media_links; Type: TABLE; Schema: public; Owner: clickup
--

CREATE TABLE public.email_media_links (
    id integer NOT NULL,
    email_id integer NOT NULL,
    media_file_id integer NOT NULL,
    part_id text,
    content_id text,
    disposition text,
    created_at timestamp with time zone DEFAULT now(),
    CONSTRAINT email_media_links_disposition_check CHECK ((disposition = ANY (ARRAY['attachment'::text, 'inline'::text])))
);


ALTER TABLE public.email_media_links OWNER TO clickup;

--
-- TOC entry 407 (class 1259 OID 711108)
-- Name: email_media_links_id_seq; Type: SEQUENCE; Schema: public; Owner: clickup
--

CREATE SEQUENCE public.email_media_links_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.email_media_links_id_seq OWNER TO clickup;

--
-- TOC entry 5259 (class 0 OID 0)
-- Dependencies: 407
-- Name: email_media_links_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: clickup
--

ALTER SEQUENCE public.email_media_links_id_seq OWNED BY public.email_media_links.id;


--
-- TOC entry 373 (class 1259 OID 642672)
-- Name: email_review_queue; Type: TABLE; Schema: public; Owner: clickup
--

CREATE TABLE public.email_review_queue (
    id integer NOT NULL,
    email_id integer,
    suggested_project_id integer,
    confidence_score numeric(3,2),
    ai_reasoning text,
    validation_reasons text,
    created_at timestamp without time zone DEFAULT now(),
    reviewed_at timestamp without time zone,
    reviewed_by_user_id integer,
    final_project_id integer
);


ALTER TABLE public.email_review_queue OWNER TO clickup;

--
-- TOC entry 372 (class 1259 OID 642671)
-- Name: email_review_queue_id_seq; Type: SEQUENCE; Schema: public; Owner: clickup
--

CREATE SEQUENCE public.email_review_queue_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.email_review_queue_id_seq OWNER TO clickup;

--
-- TOC entry 5262 (class 0 OID 0)
-- Dependencies: 372
-- Name: email_review_queue_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: clickup
--

ALTER SEQUENCE public.email_review_queue_id_seq OWNED BY public.email_review_queue.id;


--
-- TOC entry 406 (class 1259 OID 696987)
-- Name: estimate_job_options; Type: TABLE; Schema: public; Owner: clickup
--

CREATE TABLE public.estimate_job_options (
    id integer NOT NULL,
    estimate_job_id integer NOT NULL,
    option_type_id integer NOT NULL,
    selected_value text NOT NULL,
    created_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP,
    created_by_user_id integer
);


ALTER TABLE public.estimate_job_options OWNER TO clickup;

--
-- TOC entry 405 (class 1259 OID 696986)
-- Name: estimate_job_options_id_seq; Type: SEQUENCE; Schema: public; Owner: clickup
--

ALTER TABLE public.estimate_job_options ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.estimate_job_options_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- TOC entry 348 (class 1259 OID 166987)
-- Name: estimate_jobs; Type: TABLE; Schema: public; Owner: clickup
--

CREATE TABLE public.estimate_jobs (
    id integer NOT NULL,
    estimate_id integer NOT NULL,
    job_id integer NOT NULL,
    generated_description text,
    created_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP,
    modified_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP,
    created_by_user_id integer,
    modified_by_user_id integer
);


ALTER TABLE public.estimate_jobs OWNER TO clickup;

--
-- TOC entry 347 (class 1259 OID 166986)
-- Name: estimate_jobs_id_seq; Type: SEQUENCE; Schema: public; Owner: clickup
--

CREATE SEQUENCE public.estimate_jobs_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.estimate_jobs_id_seq OWNER TO clickup;

--
-- TOC entry 5267 (class 0 OID 0)
-- Dependencies: 347
-- Name: estimate_jobs_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: clickup
--

ALTER SEQUENCE public.estimate_jobs_id_seq OWNED BY public.estimate_jobs.id;


--
-- TOC entry 346 (class 1259 OID 166972)
-- Name: estimates; Type: TABLE; Schema: public; Owner: clickup
--

CREATE TABLE public.estimates (
    id integer NOT NULL,
    project_id integer NOT NULL,
    estimate_number character varying(50) NOT NULL,
    created_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP,
    status_id integer,
    modified_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP,
    modified_by_user_id integer,
    created_by_user_id integer,
    total_contract_value bigint,
    bid_sent_date date,
    bid_accepted_date date,
    estimate_lead_time interval
);


ALTER TABLE public.estimates OWNER TO clickup;

--
-- TOC entry 5269 (class 0 OID 0)
-- Dependencies: 346
-- Name: COLUMN estimates.estimate_lead_time; Type: COMMENT; Schema: public; Owner: clickup
--

COMMENT ON COLUMN public.estimates.estimate_lead_time IS 'Lead time for the estimate measured in weeks';


--
-- TOC entry 345 (class 1259 OID 166971)
-- Name: estimates_id_seq; Type: SEQUENCE; Schema: public; Owner: clickup
--

CREATE SEQUENCE public.estimates_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.estimates_id_seq OWNER TO clickup;

--
-- TOC entry 5271 (class 0 OID 0)
-- Dependencies: 345
-- Name: estimates_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: clickup
--

ALTER SEQUENCE public.estimates_id_seq OWNED BY public.estimates.id;


--
-- TOC entry 394 (class 1259 OID 687927)
-- Name: fire_pit_variant_categories; Type: TABLE; Schema: public; Owner: clickup
--

CREATE TABLE public.fire_pit_variant_categories (
    id integer NOT NULL,
    variant_id integer NOT NULL,
    product_category_id integer NOT NULL
);


ALTER TABLE public.fire_pit_variant_categories OWNER TO clickup;

--
-- TOC entry 393 (class 1259 OID 687926)
-- Name: fire_pit_variant_categories_id_seq; Type: SEQUENCE; Schema: public; Owner: clickup
--

CREATE SEQUENCE public.fire_pit_variant_categories_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.fire_pit_variant_categories_id_seq OWNER TO clickup;

--
-- TOC entry 5274 (class 0 OID 0)
-- Dependencies: 393
-- Name: fire_pit_variant_categories_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: clickup
--

ALTER SEQUENCE public.fire_pit_variant_categories_id_seq OWNED BY public.fire_pit_variant_categories.id;


--
-- TOC entry 392 (class 1259 OID 687916)
-- Name: fire_pit_variants; Type: TABLE; Schema: public; Owner: clickup
--

CREATE TABLE public.fire_pit_variants (
    id integer NOT NULL,
    shape character varying(16) NOT NULL,
    length_in numeric,
    width_in numeric,
    height_in numeric,
    diameter_in numeric,
    burner_type character varying(16) NOT NULL,
    burner_length_in numeric,
    burner_width_in numeric,
    burner_diameter_in numeric,
    btu integer NOT NULL,
    CONSTRAINT fire_pit_variants_burner_type_check CHECK (((burner_type)::text = ANY ((ARRAY['H-burner'::character varying, 'round'::character varying])::text[]))),
    CONSTRAINT fire_pit_variants_shape_check CHECK (((shape)::text = ANY ((ARRAY['rectangle'::character varying, 'bowl'::character varying, 'cylinder'::character varying])::text[])))
);


ALTER TABLE public.fire_pit_variants OWNER TO clickup;

--
-- TOC entry 391 (class 1259 OID 687915)
-- Name: fire_pit_variants_id_seq; Type: SEQUENCE; Schema: public; Owner: clickup
--

CREATE SEQUENCE public.fire_pit_variants_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.fire_pit_variants_id_seq OWNER TO clickup;

--
-- TOC entry 5277 (class 0 OID 0)
-- Dependencies: 391
-- Name: fire_pit_variants_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: clickup
--

ALTER SEQUENCE public.fire_pit_variants_id_seq OWNED BY public.fire_pit_variants.id;


--
-- TOC entry 386 (class 1259 OID 649854)
-- Name: forecast_periods; Type: TABLE; Schema: public; Owner: clickup
--

CREATE TABLE public.forecast_periods (
    id bigint NOT NULL,
    week_start date NOT NULL,
    len_weeks integer DEFAULT 4 NOT NULL,
    status text DEFAULT 'open'::text NOT NULL,
    notes text,
    created_at timestamp without time zone DEFAULT now(),
    created_by_user_id integer,
    modified_at timestamp without time zone DEFAULT now(),
    modified_by_user_id integer,
    CONSTRAINT forecast_periods_len_weeks_check CHECK (((len_weeks >= 1) AND (len_weeks <= 8))),
    CONSTRAINT forecast_periods_status_check CHECK ((status = ANY (ARRAY['open'::text, 'reviewing'::text, 'closed'::text]))),
    CONSTRAINT forecast_periods_week_start_check CHECK ((EXTRACT(dow FROM week_start) = (0)::numeric))
);


ALTER TABLE public.forecast_periods OWNER TO clickup;

--
-- TOC entry 385 (class 1259 OID 649853)
-- Name: forecast_periods_id_seq; Type: SEQUENCE; Schema: public; Owner: clickup
--

CREATE SEQUENCE public.forecast_periods_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.forecast_periods_id_seq OWNER TO clickup;

--
-- TOC entry 5280 (class 0 OID 0)
-- Dependencies: 385
-- Name: forecast_periods_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: clickup
--

ALTER SEQUENCE public.forecast_periods_id_seq OWNED BY public.forecast_periods.id;


--
-- TOC entry 290 (class 1259 OID 145942)
-- Name: internal_people; Type: TABLE; Schema: public; Owner: clickup
--

CREATE TABLE public.internal_people (
    id integer NOT NULL,
    email character varying(255) NOT NULL,
    uuid uuid NOT NULL,
    dark_mode boolean NOT NULL,
    active boolean DEFAULT true,
    created_by_user_id integer,
    modified_by_user_id integer
);


ALTER TABLE public.internal_people OWNER TO clickup;

--
-- TOC entry 319 (class 1259 OID 148641)
-- Name: jobs; Type: TABLE; Schema: public; Owner: clickup
--

CREATE TABLE public.jobs (
    id integer NOT NULL,
    project_id integer NOT NULL,
    name text NOT NULL,
    description text,
    created_at timestamp without time zone DEFAULT now(),
    updated_at timestamp without time zone DEFAULT now(),
    start_date date,
    due_date date,
    status_id integer,
    product_category_id integer,
    square_inches numeric(10,2),
    notes text,
    created_by_user_id integer,
    modified_by_user_id integer,
    modified_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP,
    retail_archived numeric(12,2),
    number_of_pieces integer,
    break_even numeric,
    contract_value bigint,
    material_cost bigint,
    concrete_color_id integer,
    etched boolean DEFAULT false,
    margin integer,
    was_inventory boolean DEFAULT false,
    upsell_amount bigint,
    inventory_contract_value bigint
);


ALTER TABLE public.jobs OWNER TO clickup;

--
-- TOC entry 5283 (class 0 OID 0)
-- Dependencies: 319
-- Name: COLUMN jobs.contract_value; Type: COMMENT; Schema: public; Owner: clickup
--

COMMENT ON COLUMN public.jobs.contract_value IS 'Contract value in cents or smallest currency unit';


--
-- TOC entry 5284 (class 0 OID 0)
-- Dependencies: 319
-- Name: COLUMN jobs.material_cost; Type: COMMENT; Schema: public; Owner: clickup
--

COMMENT ON COLUMN public.jobs.material_cost IS 'Material cost in cents or smallest currency unit';


--
-- TOC entry 5285 (class 0 OID 0)
-- Dependencies: 319
-- Name: COLUMN jobs.inventory_contract_value; Type: COMMENT; Schema: public; Owner: clickup
--

COMMENT ON COLUMN public.jobs.inventory_contract_value IS 'Original contract value when job was in inventory, before upsell amount was added';


--
-- TOC entry 318 (class 1259 OID 148640)
-- Name: jobs_id_seq; Type: SEQUENCE; Schema: public; Owner: clickup
--

CREATE SEQUENCE public.jobs_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.jobs_id_seq OWNER TO clickup;

--
-- TOC entry 5287 (class 0 OID 0)
-- Dependencies: 318
-- Name: jobs_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: clickup
--

ALTER SEQUENCE public.jobs_id_seq OWNED BY public.jobs.id;


--
-- TOC entry 377 (class 1259 OID 649269)
-- Name: media_categories; Type: TABLE; Schema: public; Owner: clickup
--

CREATE TABLE public.media_categories (
    id integer NOT NULL,
    category_name character varying(100) NOT NULL,
    description text,
    created_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP
);


ALTER TABLE public.media_categories OWNER TO clickup;

--
-- TOC entry 376 (class 1259 OID 649268)
-- Name: media_categories_id_seq; Type: SEQUENCE; Schema: public; Owner: clickup
--

CREATE SEQUENCE public.media_categories_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.media_categories_id_seq OWNER TO clickup;

--
-- TOC entry 5290 (class 0 OID 0)
-- Dependencies: 376
-- Name: media_categories_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: clickup
--

ALTER SEQUENCE public.media_categories_id_seq OWNED BY public.media_categories.id;


--
-- TOC entry 379 (class 1259 OID 649344)
-- Name: media_files; Type: TABLE; Schema: public; Owner: clickup
--

CREATE TABLE public.media_files (
    id integer NOT NULL,
    filename character varying(255) NOT NULL,
    original_filename character varying(255),
    media_type_id integer,
    media_category_id integer,
    file_size_bytes bigint,
    mime_type character varying(100),
    file_extension character varying(10),
    image_width integer,
    image_height integer,
    video_duration_seconds integer,
    video_resolution character varying(20),
    project_id integer,
    product_category_id integer,
    job_id integer,
    title character varying(255),
    description text,
    tags text[],
    is_active boolean DEFAULT true,
    is_public boolean DEFAULT false,
    created_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP,
    modified_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP,
    created_by_user_id integer,
    modified_by_user_id integer,
    gcs_bucket_name character varying(255),
    gcs_object_path character varying(500),
    gcs_public_url text,
    gcs_signed_url text,
    gcs_generation bigint
);


ALTER TABLE public.media_files OWNER TO clickup;

--
-- TOC entry 378 (class 1259 OID 649343)
-- Name: media_files_id_seq; Type: SEQUENCE; Schema: public; Owner: clickup
--

CREATE SEQUENCE public.media_files_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.media_files_id_seq OWNER TO clickup;

--
-- TOC entry 5293 (class 0 OID 0)
-- Dependencies: 378
-- Name: media_files_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: clickup
--

ALTER SEQUENCE public.media_files_id_seq OWNED BY public.media_files.id;


--
-- TOC entry 375 (class 1259 OID 649245)
-- Name: media_types; Type: TABLE; Schema: public; Owner: clickup
--

CREATE TABLE public.media_types (
    id integer NOT NULL,
    type_name character varying(50) NOT NULL,
    description text,
    created_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP
);


ALTER TABLE public.media_types OWNER TO clickup;

--
-- TOC entry 289 (class 1259 OID 145929)
-- Name: people; Type: TABLE; Schema: public; Owner: clickup
--

CREATE TABLE public.people (
    employee_id integer NOT NULL,
    first_name character varying(255) NOT NULL,
    last_name character varying(255) NOT NULL,
    company_id integer,
    email character varying(255) NOT NULL,
    active boolean DEFAULT true,
    created_by_user_id integer,
    modified_by_user_id integer,
    team character varying(50)
);


ALTER TABLE public.people OWNER TO clickup;

--
-- TOC entry 297 (class 1259 OID 145983)
-- Name: product_category; Type: TABLE; Schema: public; Owner: clickup
--

CREATE TABLE public.product_category (
    id integer NOT NULL,
    product_category_name character varying(255) NOT NULL,
    archived boolean NOT NULL,
    created_by_user_id integer,
    modified_by_user_id integer,
    created_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP,
    modified_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP,
    quickbooks_item_id character varying(50)
);


ALTER TABLE public.product_category OWNER TO clickup;

--
-- TOC entry 283 (class 1259 OID 145903)
-- Name: projects; Type: TABLE; Schema: public; Owner: clickup
--

CREATE TABLE public.projects (
    id integer NOT NULL,
    name text,
    hours integer,
    contract_id integer,
    created_at timestamp without time zone DEFAULT (now() AT TIME ZONE 'America/Denver'::text),
    start_date date,
    company_id integer,
    updated_at timestamp without time zone,
    closed_at timestamp without time zone,
    archived boolean,
    due_date date,
    time_estimate_seconds integer,
    project_category_id integer,
    contract_value bigint,
    material_cost bigint,
    product_category_id integer,
    status_id integer DEFAULT 2,
    concrete_color_id integer,
    address_id integer,
    work_category integer,
    project_open boolean DEFAULT true NOT NULL,
    clickup_task_id text,
    notes text,
    created_by_user_id integer,
    modified_by_user_id integer,
    modified_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP,
    bid_accepted_date date
);


ALTER TABLE public.projects OWNER TO clickup;

--
-- TOC entry 380 (class 1259 OID 649447)
-- Name: media_files_with_details; Type: VIEW; Schema: public; Owner: clickup
--

CREATE VIEW public.media_files_with_details AS
 SELECT mf.id,
    mf.filename,
    mf.original_filename,
    mf.title,
    mf.description,
    mf.tags,
    mt.type_name AS media_type_name,
    mc.category_name AS media_category_name,
    mf.gcs_bucket_name,
    mf.gcs_object_path,
    mf.gcs_public_url,
    mf.gcs_signed_url,
    mf.file_size_bytes,
    mf.mime_type,
    mf.file_extension,
    mf.image_width,
    mf.image_height,
    mf.video_duration_seconds,
    mf.video_resolution,
    mf.project_id,
    p.name AS project_name,
    mf.product_category_id,
    pc.product_category_name,
    mf.job_id,
    j.name AS job_name,
    mf.is_active,
    mf.is_public,
    mf.created_at,
    mf.modified_at,
    (((creator.first_name)::text || ' '::text) || (creator.last_name)::text) AS created_by_name,
    (((modifier.first_name)::text || ' '::text) || (modifier.last_name)::text) AS modified_by_name
   FROM (((((((public.media_files mf
     LEFT JOIN public.media_types mt ON ((mf.media_type_id = mt.id)))
     LEFT JOIN public.media_categories mc ON ((mf.media_category_id = mc.id)))
     LEFT JOIN public.projects p ON ((mf.project_id = p.id)))
     LEFT JOIN public.product_category pc ON ((mf.product_category_id = pc.id)))
     LEFT JOIN public.jobs j ON ((mf.job_id = j.id)))
     LEFT JOIN public.people creator ON ((mf.created_by_user_id = creator.employee_id)))
     LEFT JOIN public.people modifier ON ((mf.modified_by_user_id = modifier.employee_id)));


ALTER VIEW public.media_files_with_details OWNER TO clickup;

--
-- TOC entry 374 (class 1259 OID 649244)
-- Name: media_types_id_seq; Type: SEQUENCE; Schema: public; Owner: clickup
--

CREATE SEQUENCE public.media_types_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.media_types_id_seq OWNER TO clickup;

--
-- TOC entry 5300 (class 0 OID 0)
-- Dependencies: 374
-- Name: media_types_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: clickup
--

ALTER SEQUENCE public.media_types_id_seq OWNED BY public.media_types.id;


--
-- TOC entry 352 (class 1259 OID 580273)
-- Name: next_actions; Type: TABLE; Schema: public; Owner: clickup
--

CREATE TABLE public.next_actions (
    id integer NOT NULL,
    project_id integer NOT NULL,
    name text NOT NULL,
    description text,
    due_date date,
    closed boolean DEFAULT false NOT NULL,
    created_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP,
    modified_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP,
    created_by_user_id integer,
    modified_by_user_id integer,
    contact_id integer,
    order_position integer,
    next boolean DEFAULT false NOT NULL,
    job_id integer
);


ALTER TABLE public.next_actions OWNER TO clickup;

--
-- TOC entry 5302 (class 0 OID 0)
-- Dependencies: 352
-- Name: TABLE next_actions; Type: COMMENT; Schema: public; Owner: clickup
--

COMMENT ON TABLE public.next_actions IS 'Stores next actions related to projects';


--
-- TOC entry 5303 (class 0 OID 0)
-- Dependencies: 352
-- Name: COLUMN next_actions.contact_id; Type: COMMENT; Schema: public; Owner: clickup
--

COMMENT ON COLUMN public.next_actions.contact_id IS 'References a contact associated with this next action';


--
-- TOC entry 5304 (class 0 OID 0)
-- Dependencies: 352
-- Name: COLUMN next_actions.order_position; Type: COMMENT; Schema: public; Owner: clickup
--

COMMENT ON COLUMN public.next_actions.order_position IS 'Defines the display order of next actions within each project';


--
-- TOC entry 351 (class 1259 OID 580272)
-- Name: next_actions_id_seq; Type: SEQUENCE; Schema: public; Owner: clickup
--

ALTER TABLE public.next_actions ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.next_actions_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- TOC entry 400 (class 1259 OID 696904)
-- Name: option_types; Type: TABLE; Schema: public; Owner: clickup
--

CREATE TABLE public.option_types (
    id integer NOT NULL,
    name character varying(100) NOT NULL,
    display_name character varying(255) NOT NULL,
    description text,
    input_type character varying(50) DEFAULT 'select'::character varying NOT NULL,
    is_required_default boolean DEFAULT false,
    created_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP,
    modified_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP,
    created_by_user_id integer,
    modified_by_user_id integer
);


ALTER TABLE public.option_types OWNER TO clickup;

--
-- TOC entry 399 (class 1259 OID 696903)
-- Name: option_types_id_seq; Type: SEQUENCE; Schema: public; Owner: clickup
--

ALTER TABLE public.option_types ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.option_types_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- TOC entry 402 (class 1259 OID 696928)
-- Name: option_values; Type: TABLE; Schema: public; Owner: clickup
--

CREATE TABLE public.option_values (
    id integer NOT NULL,
    option_type_id integer NOT NULL,
    value character varying(1000) NOT NULL,
    display_name character varying(250) NOT NULL,
    sort_order integer DEFAULT 0,
    is_active boolean DEFAULT true,
    created_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP,
    created_by_user_id integer,
    modified_by_user_id integer
);


ALTER TABLE public.option_values OWNER TO clickup;

--
-- TOC entry 401 (class 1259 OID 696927)
-- Name: option_values_id_seq; Type: SEQUENCE; Schema: public; Owner: clickup
--

ALTER TABLE public.option_values ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.option_values_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- TOC entry 286 (class 1259 OID 145917)
-- Name: payment_status; Type: TABLE; Schema: public; Owner: clickup
--

CREATE TABLE public.payment_status (
    id integer NOT NULL,
    name character varying(255) NOT NULL,
    created_by_user_id integer,
    modified_by_user_id integer,
    created_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP,
    modified_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP
);


ALTER TABLE public.payment_status OWNER TO clickup;

--
-- TOC entry 285 (class 1259 OID 145916)
-- Name: payment_status_id_seq; Type: SEQUENCE; Schema: public; Owner: clickup
--

CREATE SEQUENCE public.payment_status_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.payment_status_id_seq OWNER TO clickup;

--
-- TOC entry 5312 (class 0 OID 0)
-- Dependencies: 285
-- Name: payment_status_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: clickup
--

ALTER SEQUENCE public.payment_status_id_seq OWNED BY public.payment_status.id;


--
-- TOC entry 288 (class 1259 OID 145928)
-- Name: people_employee_id_seq; Type: SEQUENCE; Schema: public; Owner: clickup
--

CREATE SEQUENCE public.people_employee_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.people_employee_id_seq OWNER TO clickup;

--
-- TOC entry 5314 (class 0 OID 0)
-- Dependencies: 288
-- Name: people_employee_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: clickup
--

ALTER SEQUENCE public.people_employee_id_seq OWNED BY public.people.employee_id;


--
-- TOC entry 307 (class 1259 OID 146079)
-- Name: priority; Type: TABLE; Schema: public; Owner: clickup
--

CREATE TABLE public.priority (
    id integer NOT NULL,
    priority_name character varying(255) NOT NULL,
    created_by_user_id integer,
    modified_by_user_id integer
);


ALTER TABLE public.priority OWNER TO clickup;

--
-- TOC entry 306 (class 1259 OID 146078)
-- Name: priority_id_seq; Type: SEQUENCE; Schema: public; Owner: clickup
--

CREATE SEQUENCE public.priority_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.priority_id_seq OWNER TO clickup;

--
-- TOC entry 5317 (class 0 OID 0)
-- Dependencies: 306
-- Name: priority_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: clickup
--

ALTER SEQUENCE public.priority_id_seq OWNED BY public.priority.id;


--
-- TOC entry 362 (class 1259 OID 580415)
-- Name: product_category_actions; Type: TABLE; Schema: public; Owner: clickup
--

CREATE TABLE public.product_category_actions (
    id integer NOT NULL,
    product_category_id integer NOT NULL,
    action_id integer NOT NULL,
    created_at timestamp without time zone DEFAULT now(),
    modified_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP,
    created_by_user_id integer,
    modified_by_user_id integer
);


ALTER TABLE public.product_category_actions OWNER TO clickup;

--
-- TOC entry 5319 (class 0 OID 0)
-- Dependencies: 362
-- Name: TABLE product_category_actions; Type: COMMENT; Schema: public; Owner: clickup
--

COMMENT ON TABLE public.product_category_actions IS 'Links actions to product categories for templated project planning';


--
-- TOC entry 361 (class 1259 OID 580414)
-- Name: product_category_actions_id_seq; Type: SEQUENCE; Schema: public; Owner: clickup
--

ALTER TABLE public.product_category_actions ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.product_category_actions_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- TOC entry 296 (class 1259 OID 145982)
-- Name: product_category_id_seq; Type: SEQUENCE; Schema: public; Owner: clickup
--

CREATE SEQUENCE public.product_category_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.product_category_id_seq OWNER TO clickup;

--
-- TOC entry 5322 (class 0 OID 0)
-- Dependencies: 296
-- Name: product_category_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: clickup
--

ALTER SEQUENCE public.product_category_id_seq OWNED BY public.product_category.id;


--
-- TOC entry 404 (class 1259 OID 696956)
-- Name: product_category_option_types; Type: TABLE; Schema: public; Owner: clickup
--

CREATE TABLE public.product_category_option_types (
    id integer NOT NULL,
    product_category_id integer NOT NULL,
    option_type_id integer NOT NULL,
    is_required boolean DEFAULT false,
    sort_order integer DEFAULT 0,
    created_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP,
    created_by_user_id integer,
    modified_by_user_id integer
);


ALTER TABLE public.product_category_option_types OWNER TO clickup;

--
-- TOC entry 403 (class 1259 OID 696955)
-- Name: product_category_option_types_id_seq; Type: SEQUENCE; Schema: public; Owner: clickup
--

ALTER TABLE public.product_category_option_types ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.product_category_option_types_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- TOC entry 325 (class 1259 OID 148894)
-- Name: product_category_supplies; Type: TABLE; Schema: public; Owner: clickup
--

CREATE TABLE public.product_category_supplies (
    id integer NOT NULL,
    product_category_id integer NOT NULL,
    supply_id integer NOT NULL,
    created_at timestamp without time zone DEFAULT now(),
    updated_at timestamp without time zone DEFAULT now(),
    created_by_user_id integer,
    modified_by_user_id integer,
    modified_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP
);


ALTER TABLE public.product_category_supplies OWNER TO clickup;

--
-- TOC entry 324 (class 1259 OID 148893)
-- Name: product_category_supplies_id_seq; Type: SEQUENCE; Schema: public; Owner: clickup
--

CREATE SEQUENCE public.product_category_supplies_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.product_category_supplies_id_seq OWNER TO clickup;

--
-- TOC entry 5327 (class 0 OID 0)
-- Dependencies: 324
-- Name: product_category_supplies_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: clickup
--

ALTER SEQUENCE public.product_category_supplies_id_seq OWNED BY public.product_category_supplies.id;


--
-- TOC entry 383 (class 1259 OID 649743)
-- Name: production_capacity_weekly; Type: TABLE; Schema: public; Owner: clickup
--

CREATE TABLE public.production_capacity_weekly (
    id bigint NOT NULL,
    employee_id integer NOT NULL,
    week_start date NOT NULL,
    planned_hours numeric(6,2) DEFAULT 0 NOT NULL,
    pto_hours numeric(6,2) DEFAULT 0 NOT NULL,
    net_hours numeric(6,2) GENERATED ALWAYS AS (GREATEST((planned_hours - pto_hours), (0)::numeric)) STORED,
    created_at timestamp without time zone DEFAULT now(),
    modified_at timestamp without time zone DEFAULT now(),
    created_by_user_id integer,
    modified_by_user_id integer,
    CONSTRAINT chk_nonneg CHECK (((planned_hours >= (0)::numeric) AND (pto_hours >= (0)::numeric))),
    CONSTRAINT chk_sunday CHECK ((EXTRACT(dow FROM week_start) = (0)::numeric))
);


ALTER TABLE public.production_capacity_weekly OWNER TO clickup;

--
-- TOC entry 382 (class 1259 OID 649742)
-- Name: production_capacity_weekly_id_seq; Type: SEQUENCE; Schema: public; Owner: clickup
--

ALTER TABLE public.production_capacity_weekly ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.production_capacity_weekly_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- TOC entry 384 (class 1259 OID 649762)
-- Name: production_capacity_weekly_totals; Type: VIEW; Schema: public; Owner: clickup
--

CREATE VIEW public.production_capacity_weekly_totals AS
 SELECT production_capacity_weekly.week_start,
    sum(production_capacity_weekly.planned_hours) AS planned_hours,
    sum(production_capacity_weekly.pto_hours) AS pto_hours,
    sum(production_capacity_weekly.net_hours) AS net_hours
   FROM public.production_capacity_weekly
  GROUP BY production_capacity_weekly.week_start;


ALTER VIEW public.production_capacity_weekly_totals OWNER TO clickup;

--
-- TOC entry 315 (class 1259 OID 147782)
-- Name: project_assignments; Type: TABLE; Schema: public; Owner: clickup
--

CREATE TABLE public.project_assignments (
    id integer NOT NULL,
    project_id integer NOT NULL,
    user_id integer NOT NULL,
    assigned_at timestamp without time zone DEFAULT now(),
    created_by_user_id integer,
    modified_by_user_id integer,
    created_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP,
    modified_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP
);


ALTER TABLE public.project_assignments OWNER TO clickup;

--
-- TOC entry 314 (class 1259 OID 147781)
-- Name: project_assignments_id_seq; Type: SEQUENCE; Schema: public; Owner: clickup
--

CREATE SEQUENCE public.project_assignments_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.project_assignments_id_seq OWNER TO clickup;

--
-- TOC entry 5333 (class 0 OID 0)
-- Dependencies: 314
-- Name: project_assignments_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: clickup
--

ALTER SEQUENCE public.project_assignments_id_seq OWNED BY public.project_assignments.id;


--
-- TOC entry 302 (class 1259 OID 146014)
-- Name: project_categories; Type: TABLE; Schema: public; Owner: clickup
--

CREATE TABLE public.project_categories (
    id integer NOT NULL,
    task_categories character varying(255) NOT NULL,
    created_by_user_id integer,
    modified_by_user_id integer,
    created_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP,
    modified_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP
);


ALTER TABLE public.project_categories OWNER TO clickup;

--
-- TOC entry 301 (class 1259 OID 146013)
-- Name: project_categories_id_seq; Type: SEQUENCE; Schema: public; Owner: clickup
--

CREATE SEQUENCE public.project_categories_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.project_categories_id_seq OWNER TO clickup;

--
-- TOC entry 5336 (class 0 OID 0)
-- Dependencies: 301
-- Name: project_categories_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: clickup
--

ALTER SEQUENCE public.project_categories_id_seq OWNED BY public.project_categories.id;


--
-- TOC entry 299 (class 1259 OID 145990)
-- Name: project_classification; Type: TABLE; Schema: public; Owner: clickup
--

CREATE TABLE public.project_classification (
    id integer NOT NULL,
    project_classification_name character varying(255) NOT NULL,
    created_by_user_id integer,
    modified_by_user_id integer
);


ALTER TABLE public.project_classification OWNER TO clickup;

--
-- TOC entry 298 (class 1259 OID 145989)
-- Name: project_classification_id_seq; Type: SEQUENCE; Schema: public; Owner: clickup
--

CREATE SEQUENCE public.project_classification_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.project_classification_id_seq OWNER TO clickup;

--
-- TOC entry 5339 (class 0 OID 0)
-- Dependencies: 298
-- Name: project_classification_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: clickup
--

ALTER SEQUENCE public.project_classification_id_seq OWNED BY public.project_classification.id;


--
-- TOC entry 364 (class 1259 OID 580507)
-- Name: project_contacts; Type: TABLE; Schema: public; Owner: clickup
--

CREATE TABLE public.project_contacts (
    id integer NOT NULL,
    project_id integer NOT NULL,
    contact_id integer NOT NULL,
    contact_type_id integer,
    created_at timestamp without time zone DEFAULT now()
);


ALTER TABLE public.project_contacts OWNER TO clickup;

--
-- TOC entry 363 (class 1259 OID 580506)
-- Name: project_contacts_id_seq; Type: SEQUENCE; Schema: public; Owner: clickup
--

CREATE SEQUENCE public.project_contacts_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.project_contacts_id_seq OWNER TO clickup;

--
-- TOC entry 5342 (class 0 OID 0)
-- Dependencies: 363
-- Name: project_contacts_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: clickup
--

ALTER SEQUENCE public.project_contacts_id_seq OWNED BY public.project_contacts.id;


--
-- TOC entry 287 (class 1259 OID 145923)
-- Name: project_employee; Type: TABLE; Schema: public; Owner: clickup
--

CREATE TABLE public.project_employee (
    project_id integer NOT NULL,
    employee_id integer NOT NULL,
    created_by_user_id integer,
    modified_by_user_id integer
);


ALTER TABLE public.project_employee OWNER TO clickup;

--
-- TOC entry 317 (class 1259 OID 148614)
-- Name: project_name_history; Type: TABLE; Schema: public; Owner: clickup
--

CREATE TABLE public.project_name_history (
    id integer NOT NULL,
    project_id integer NOT NULL,
    old_name text NOT NULL,
    changed_at timestamp without time zone DEFAULT now(),
    created_by_user_id integer,
    modified_by_user_id integer
);


ALTER TABLE public.project_name_history OWNER TO clickup;

--
-- TOC entry 316 (class 1259 OID 148613)
-- Name: project_name_history_id_seq; Type: SEQUENCE; Schema: public; Owner: clickup
--

CREATE SEQUENCE public.project_name_history_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.project_name_history_id_seq OWNER TO clickup;

--
-- TOC entry 5346 (class 0 OID 0)
-- Dependencies: 316
-- Name: project_name_history_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: clickup
--

ALTER SEQUENCE public.project_name_history_id_seq OWNED BY public.project_name_history.id;


--
-- TOC entry 282 (class 1259 OID 145902)
-- Name: projects_id_seq; Type: SEQUENCE; Schema: public; Owner: clickup
--

CREATE SEQUENCE public.projects_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.projects_id_seq OWNER TO clickup;

--
-- TOC entry 5348 (class 0 OID 0)
-- Dependencies: 282
-- Name: projects_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: clickup
--

ALTER SEQUENCE public.projects_id_seq OWNED BY public.projects.id;


--
-- TOC entry 331 (class 1259 OID 148992)
-- Name: purchase_orders; Type: TABLE; Schema: public; Owner: clickup
--

CREATE TABLE public.purchase_orders (
    id integer NOT NULL,
    vendor_id integer,
    po_number text NOT NULL,
    order_date date DEFAULT CURRENT_DATE,
    expected_delivery date,
    status text NOT NULL,
    total_amount numeric(12,2),
    notes text,
    created_at timestamp without time zone DEFAULT now(),
    updated_at timestamp without time zone DEFAULT now(),
    created_by_user_id integer,
    modified_by_user_id integer
);


ALTER TABLE public.purchase_orders OWNER TO clickup;

--
-- TOC entry 330 (class 1259 OID 148991)
-- Name: purchase_orders_id_seq; Type: SEQUENCE; Schema: public; Owner: clickup
--

CREATE SEQUENCE public.purchase_orders_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.purchase_orders_id_seq OWNER TO clickup;

--
-- TOC entry 5351 (class 0 OID 0)
-- Dependencies: 330
-- Name: purchase_orders_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: clickup
--

ALTER SEQUENCE public.purchase_orders_id_seq OWNED BY public.purchase_orders.id;


--
-- TOC entry 275 (class 1259 OID 145820)
-- Name: quickbooks_customers; Type: TABLE; Schema: public; Owner: clickup
--

CREATE TABLE public.quickbooks_customers (
    first_name text,
    last_name text,
    company_name text,
    quickbooks_id integer,
    email text,
    phone text,
    created_at timestamp without time zone DEFAULT now(),
    updated_at timestamp without time zone DEFAULT now(),
    display_name text,
    created_by_user_id integer,
    modified_by_user_id integer,
    id integer NOT NULL,
    customer_type_id integer,
    domain text
);


ALTER TABLE public.quickbooks_customers OWNER TO clickup;

--
-- TOC entry 344 (class 1259 OID 166858)
-- Name: quickbooks_customers_id_seq; Type: SEQUENCE; Schema: public; Owner: clickup
--

CREATE SEQUENCE public.quickbooks_customers_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.quickbooks_customers_id_seq OWNER TO clickup;

--
-- TOC entry 5354 (class 0 OID 0)
-- Dependencies: 344
-- Name: quickbooks_customers_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: clickup
--

ALTER SEQUENCE public.quickbooks_customers_id_seq OWNED BY public.quickbooks_customers.id;


--
-- TOC entry 381 (class 1259 OID 649648)
-- Name: sms_sync_state; Type: TABLE; Schema: public; Owner: clickup
--

CREATE TABLE public.sms_sync_state (
    id integer DEFAULT 1 NOT NULL,
    last_page_marker text,
    last_processed_timestamp timestamp without time zone,
    total_pages_processed integer DEFAULT 0,
    CONSTRAINT sms_sync_state_id_check CHECK ((id = 1))
);


ALTER TABLE public.sms_sync_state OWNER TO clickup;

--
-- TOC entry 291 (class 1259 OID 145948)
-- Name: status; Type: TABLE; Schema: public; Owner: clickup
--

CREATE TABLE public.status (
    id integer NOT NULL,
    status_name character varying(50) NOT NULL,
    created_by_user_id integer,
    modified_by_user_id integer,
    created_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP,
    modified_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP
);


ALTER TABLE public.status OWNER TO clickup;

--
-- TOC entry 321 (class 1259 OID 148863)
-- Name: supplies; Type: TABLE; Schema: public; Owner: clickup
--

CREATE TABLE public.supplies (
    id integer NOT NULL,
    name text NOT NULL,
    internal_sku text,
    price numeric(12,2),
    last_updated timestamp without time zone DEFAULT now() NOT NULL,
    is_raw_material boolean DEFAULT true NOT NULL,
    has_variable_price boolean DEFAULT false,
    creator_id integer NOT NULL,
    unit_of_measure text,
    created_by_user_id integer,
    modified_by_user_id integer,
    created_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP,
    modified_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP
);


ALTER TABLE public.supplies OWNER TO clickup;

--
-- TOC entry 5358 (class 0 OID 0)
-- Dependencies: 321
-- Name: COLUMN supplies.last_updated; Type: COMMENT; Schema: public; Owner: clickup
--

COMMENT ON COLUMN public.supplies.last_updated IS 'Automatically updated timestamp when the record is modified';


--
-- TOC entry 5359 (class 0 OID 0)
-- Dependencies: 321
-- Name: COLUMN supplies.creator_id; Type: COMMENT; Schema: public; Owner: clickup
--

COMMENT ON COLUMN public.supplies.creator_id IS 'References the employee_id in people table - tracks who added the supply. Initial supplies set to employee_id 1';


--
-- TOC entry 320 (class 1259 OID 148862)
-- Name: supplies_id_seq; Type: SEQUENCE; Schema: public; Owner: clickup
--

CREATE SEQUENCE public.supplies_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.supplies_id_seq OWNER TO clickup;

--
-- TOC entry 5361 (class 0 OID 0)
-- Dependencies: 320
-- Name: supplies_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: clickup
--

ALTER SEQUENCE public.supplies_id_seq OWNED BY public.supplies.id;


--
-- TOC entry 335 (class 1259 OID 152022)
-- Name: tags; Type: TABLE; Schema: public; Owner: clickup
--

CREATE TABLE public.tags (
    id integer NOT NULL,
    name text NOT NULL,
    created_at timestamp without time zone DEFAULT now(),
    updated_at timestamp without time zone DEFAULT now(),
    created_by_user_id integer,
    modified_by_user_id integer,
    modified_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP
);


ALTER TABLE public.tags OWNER TO clickup;

--
-- TOC entry 334 (class 1259 OID 152021)
-- Name: tags_id_seq; Type: SEQUENCE; Schema: public; Owner: clickup
--

CREATE SEQUENCE public.tags_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.tags_id_seq OWNER TO clickup;

--
-- TOC entry 5364 (class 0 OID 0)
-- Dependencies: 334
-- Name: tags_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: clickup
--

ALTER SEQUENCE public.tags_id_seq OWNED BY public.tags.id;


--
-- TOC entry 305 (class 1259 OID 146062)
-- Name: task_assignments; Type: TABLE; Schema: public; Owner: clickup
--

CREATE TABLE public.task_assignments (
    task_id integer NOT NULL,
    employee_id integer NOT NULL,
    created_by_user_id integer,
    modified_by_user_id integer,
    created_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP,
    modified_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP
);


ALTER TABLE public.task_assignments OWNER TO clickup;

--
-- TOC entry 387 (class 1259 OID 657031)
-- Name: task_overruns; Type: TABLE; Schema: public; Owner: clickup
--

CREATE TABLE public.task_overruns (
    task_id integer NOT NULL,
    overrun_seconds integer DEFAULT 0 NOT NULL,
    note text,
    updated_by_user_id integer,
    updated_at timestamp with time zone DEFAULT now(),
    CONSTRAINT task_overruns_nonneg CHECK ((overrun_seconds >= 0))
);


ALTER TABLE public.task_overruns OWNER TO clickup;

--
-- TOC entry 388 (class 1259 OID 657048)
-- Name: task_forecasts; Type: VIEW; Schema: public; Owner: clickup
--

CREATE VIEW public.task_forecasts AS
 SELECT t.task_id,
    NULL::integer AS forecast_remaining_seconds,
    t.overrun_seconds AS predicted_overrun_seconds,
    t.note,
    t.updated_by_user_id,
    t.updated_at
   FROM public.task_overruns t;


ALTER VIEW public.task_forecasts OWNER TO clickup;

--
-- TOC entry 272 (class 1259 OID 145710)
-- Name: task_list_raw; Type: TABLE; Schema: public; Owner: clickup
--

CREATE TABLE public.task_list_raw (
    "Task Name" character varying,
    "Task ID" character varying NOT NULL,
    "Parent Task ID" character varying,
    "Date Created" timestamp with time zone,
    "Date Updated" timestamp with time zone,
    "Date Closed" timestamp with time zone,
    "Archived" boolean,
    "Start Date" timestamp with time zone,
    "Due Date" timestamp with time zone,
    "Time Estimate" integer,
    "Time Spent" bigint,
    "List" character varying,
    "Color" character varying,
    "Contract Value" numeric,
    "Cost" numeric,
    "Project Categories" character varying,
    "Assignees" character varying,
    "Status" character varying,
    "Status Type" character varying,
    "Linked Tasks" character varying,
    "Priority" character varying,
    "Tags" character varying,
    id integer NOT NULL
);


ALTER TABLE public.task_list_raw OWNER TO clickup;

--
-- TOC entry 273 (class 1259 OID 145732)
-- Name: task_list_raw_id_seq; Type: SEQUENCE; Schema: public; Owner: clickup
--

CREATE SEQUENCE public.task_list_raw_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.task_list_raw_id_seq OWNER TO clickup;

--
-- TOC entry 5370 (class 0 OID 0)
-- Dependencies: 273
-- Name: task_list_raw_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: clickup
--

ALTER SEQUENCE public.task_list_raw_id_seq OWNED BY public.task_list_raw.id;


--
-- TOC entry 337 (class 1259 OID 152035)
-- Name: task_tags; Type: TABLE; Schema: public; Owner: clickup
--

CREATE TABLE public.task_tags (
    id integer NOT NULL,
    task_id integer NOT NULL,
    tag_id integer NOT NULL,
    created_at timestamp without time zone DEFAULT now(),
    created_by_user_id integer,
    modified_by_user_id integer,
    modified_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP
);


ALTER TABLE public.task_tags OWNER TO clickup;

--
-- TOC entry 336 (class 1259 OID 152034)
-- Name: task_tags_id_seq; Type: SEQUENCE; Schema: public; Owner: clickup
--

CREATE SEQUENCE public.task_tags_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.task_tags_id_seq OWNER TO clickup;

--
-- TOC entry 5373 (class 0 OID 0)
-- Dependencies: 336
-- Name: task_tags_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: clickup
--

ALTER SEQUENCE public.task_tags_id_seq OWNED BY public.task_tags.id;


--
-- TOC entry 350 (class 1259 OID 167343)
-- Name: task_time_allocation; Type: TABLE; Schema: public; Owner: clickup
--

CREATE TABLE public.task_time_allocation (
    id integer NOT NULL,
    task_id integer NOT NULL,
    employee_id integer NOT NULL,
    allocated_time integer,
    is_manual boolean DEFAULT false,
    calculated_at timestamp without time zone DEFAULT now(),
    created_by_user_id integer,
    modified_by_user_id integer,
    modified_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP
);


ALTER TABLE public.task_time_allocation OWNER TO clickup;

--
-- TOC entry 349 (class 1259 OID 167342)
-- Name: task_time_allocation_id_seq; Type: SEQUENCE; Schema: public; Owner: clickup
--

CREATE SEQUENCE public.task_time_allocation_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.task_time_allocation_id_seq OWNER TO clickup;

--
-- TOC entry 5376 (class 0 OID 0)
-- Dependencies: 349
-- Name: task_time_allocation_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: clickup
--

ALTER SEQUENCE public.task_time_allocation_id_seq OWNED BY public.task_time_allocation.id;


--
-- TOC entry 279 (class 1259 OID 145884)
-- Name: task_type; Type: TABLE; Schema: public; Owner: clickup
--

CREATE TABLE public.task_type (
    id integer NOT NULL,
    task_type_name text
);


ALTER TABLE public.task_type OWNER TO clickup;

--
-- TOC entry 278 (class 1259 OID 145883)
-- Name: task_type_id_seq; Type: SEQUENCE; Schema: public; Owner: clickup
--

CREATE SEQUENCE public.task_type_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.task_type_id_seq OWNER TO clickup;

--
-- TOC entry 5379 (class 0 OID 0)
-- Dependencies: 278
-- Name: task_type_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: clickup
--

ALTER SEQUENCE public.task_type_id_seq OWNED BY public.task_type.id;


--
-- TOC entry 390 (class 1259 OID 657088)
-- Name: task_week_plan; Type: TABLE; Schema: public; Owner: clickup
--

CREATE TABLE public.task_week_plan (
    id integer NOT NULL,
    task_id integer NOT NULL,
    cycle_anchor date NOT NULL,
    cycle_week integer NOT NULL,
    planned_hours_seconds integer,
    sort_index integer,
    created_at timestamp without time zone DEFAULT now(),
    modified_at timestamp without time zone DEFAULT now(),
    created_by_user_id integer,
    modified_by_user_id integer,
    CONSTRAINT task_week_plan_cycle_week_check CHECK (((cycle_week >= 1) AND (cycle_week <= 4)))
);


ALTER TABLE public.task_week_plan OWNER TO clickup;

--
-- TOC entry 389 (class 1259 OID 657087)
-- Name: task_week_plan_id_seq; Type: SEQUENCE; Schema: public; Owner: clickup
--

CREATE SEQUENCE public.task_week_plan_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.task_week_plan_id_seq OWNER TO clickup;

--
-- TOC entry 5382 (class 0 OID 0)
-- Dependencies: 389
-- Name: task_week_plan_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: clickup
--

ALTER SEQUENCE public.task_week_plan_id_seq OWNED BY public.task_week_plan.id;


--
-- TOC entry 281 (class 1259 OID 145893)
-- Name: tasks; Type: TABLE; Schema: public; Owner: clickup
--

CREATE TABLE public.tasks (
    id integer NOT NULL,
    hours integer,
    created_at timestamp without time zone,
    start_date date,
    updated_at timestamp without time zone,
    closed_at timestamp without time zone,
    archived boolean,
    due_date date,
    time_estimate_seconds integer,
    project_id integer,
    task_type_id integer,
    payment_status_id integer,
    status_id integer,
    priority_id integer,
    task_open boolean DEFAULT true NOT NULL,
    notes text,
    assignee integer,
    clickup_task_id text,
    job_id integer,
    created_by_user_id integer,
    modified_by_user_id integer,
    modified_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP
);


ALTER TABLE public.tasks OWNER TO clickup;

--
-- TOC entry 280 (class 1259 OID 145892)
-- Name: tasks_id_seq; Type: SEQUENCE; Schema: public; Owner: clickup
--

CREATE SEQUENCE public.tasks_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.tasks_id_seq OWNER TO clickup;

--
-- TOC entry 5385 (class 0 OID 0)
-- Dependencies: 280
-- Name: tasks_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: clickup
--

ALTER SEQUENCE public.tasks_id_seq OWNED BY public.tasks.id;


--
-- TOC entry 366 (class 1259 OID 580786)
-- Name: text_messages; Type: TABLE; Schema: public; Owner: clickup
--

CREATE TABLE public.text_messages (
    message_id uuid NOT NULL,
    thread_last_msg_id uuid,
    owner_phone_number text,
    contact_phone_numbers jsonb,
    author_phone_number text,
    author_external_userkey bigint,
    direction text,
    msg_timestamp timestamp with time zone,
    body text,
    media_ids jsonb,
    raw_json jsonb,
    inserted_at timestamp with time zone DEFAULT now()
);


ALTER TABLE public.text_messages OWNER TO clickup;

--
-- TOC entry 313 (class 1259 OID 146795)
-- Name: time_logs; Type: TABLE; Schema: public; Owner: clickup
--

CREATE TABLE public.time_logs (
    id integer NOT NULL,
    email character varying(255) NOT NULL,
    task_id integer NOT NULL,
    start_time timestamp without time zone,
    end_time timestamp without time zone,
    created_at timestamp without time zone DEFAULT (now() AT TIME ZONE 'America/Denver'::text),
    archived boolean,
    created_by_user_id integer,
    modified_by_user_id integer,
    modified_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP
);


ALTER TABLE public.time_logs OWNER TO clickup;

--
-- TOC entry 312 (class 1259 OID 146794)
-- Name: time_logs_id_seq; Type: SEQUENCE; Schema: public; Owner: clickup
--

CREATE SEQUENCE public.time_logs_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.time_logs_id_seq OWNER TO clickup;

--
-- TOC entry 5389 (class 0 OID 0)
-- Dependencies: 312
-- Name: time_logs_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: clickup
--

ALTER SEQUENCE public.time_logs_id_seq OWNED BY public.time_logs.id;


--
-- TOC entry 300 (class 1259 OID 146003)
-- Name: timer_sessions; Type: TABLE; Schema: public; Owner: clickup
--

CREATE TABLE public.timer_sessions (
    id integer NOT NULL,
    developer_email character varying(255) NOT NULL,
    running_timer_id integer,
    started_at timestamp without time zone,
    initial_seconds integer,
    task_id integer NOT NULL
);


ALTER TABLE public.timer_sessions OWNER TO clickup;

--
-- TOC entry 309 (class 1259 OID 146093)
-- Name: timers; Type: TABLE; Schema: public; Owner: clickup
--

CREATE TABLE public.timers (
    id integer NOT NULL,
    developer_email character varying(255) NOT NULL,
    task_id integer NOT NULL,
    seconds interval,
    created_at timestamp without time zone DEFAULT now() NOT NULL,
    updated_at timestamp without time zone,
    date date,
    notes text,
    task_name text,
    start_time timestamp without time zone,
    end_time timestamp without time zone
);


ALTER TABLE public.timers OWNER TO clickup;

--
-- TOC entry 308 (class 1259 OID 146092)
-- Name: timers_id_seq; Type: SEQUENCE; Schema: public; Owner: clickup
--

CREATE SEQUENCE public.timers_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.timers_id_seq OWNER TO clickup;

--
-- TOC entry 5393 (class 0 OID 0)
-- Dependencies: 308
-- Name: timers_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: clickup
--

ALTER SEQUENCE public.timers_id_seq OWNED BY public.timers.id;


--
-- TOC entry 311 (class 1259 OID 146778)
-- Name: user_timers; Type: TABLE; Schema: public; Owner: clickup
--

CREATE TABLE public.user_timers (
    email character varying(255) NOT NULL,
    task_id integer,
    start_time timestamp without time zone,
    is_running boolean DEFAULT false,
    time_log_id integer
);


ALTER TABLE public.user_timers OWNER TO clickup;

--
-- TOC entry 329 (class 1259 OID 148967)
-- Name: vendor_supplies; Type: TABLE; Schema: public; Owner: clickup
--

CREATE TABLE public.vendor_supplies (
    id integer NOT NULL,
    vendor_id integer,
    supply_id integer,
    vendor_sku text,
    unit_price numeric(12,2),
    minimum_order text,
    lead_time_days integer,
    is_preferred_vendor boolean DEFAULT false,
    last_purchase_date timestamp without time zone,
    notes text,
    created_at timestamp without time zone DEFAULT now(),
    updated_at timestamp without time zone DEFAULT now(),
    created_by_user_id integer,
    modified_by_user_id integer,
    modified_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP
);


ALTER TABLE public.vendor_supplies OWNER TO clickup;

--
-- TOC entry 328 (class 1259 OID 148966)
-- Name: vendor_supplies_id_seq; Type: SEQUENCE; Schema: public; Owner: clickup
--

CREATE SEQUENCE public.vendor_supplies_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.vendor_supplies_id_seq OWNER TO clickup;

--
-- TOC entry 5397 (class 0 OID 0)
-- Dependencies: 328
-- Name: vendor_supplies_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: clickup
--

ALTER SEQUENCE public.vendor_supplies_id_seq OWNED BY public.vendor_supplies.id;


--
-- TOC entry 327 (class 1259 OID 148955)
-- Name: vendors; Type: TABLE; Schema: public; Owner: clickup
--

CREATE TABLE public.vendors (
    id integer NOT NULL,
    name text NOT NULL,
    contact_person text,
    email text,
    phone text,
    address_id integer,
    payment_terms text,
    tax_id text,
    is_active boolean DEFAULT true,
    notes text,
    created_at timestamp without time zone DEFAULT now(),
    updated_at timestamp without time zone DEFAULT now()
);


ALTER TABLE public.vendors OWNER TO clickup;

--
-- TOC entry 326 (class 1259 OID 148954)
-- Name: vendors_id_seq; Type: SEQUENCE; Schema: public; Owner: clickup
--

CREATE SEQUENCE public.vendors_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.vendors_id_seq OWNER TO clickup;

--
-- TOC entry 5400 (class 0 OID 0)
-- Dependencies: 326
-- Name: vendors_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: clickup
--

ALTER SEQUENCE public.vendors_id_seq OWNED BY public.vendors.id;


--
-- TOC entry 358 (class 1259 OID 580359)
-- Name: waiting_for; Type: TABLE; Schema: public; Owner: clickup
--

CREATE TABLE public.waiting_for (
    id integer NOT NULL,
    project_id integer NOT NULL,
    name text NOT NULL,
    description text,
    created_on date,
    due_date date,
    closed boolean DEFAULT false NOT NULL,
    contact_id integer,
    created_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP,
    modified_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP,
    created_by_user_id integer,
    modified_by_user_id integer,
    job_id integer
);


ALTER TABLE public.waiting_for OWNER TO clickup;

--
-- TOC entry 5402 (class 0 OID 0)
-- Dependencies: 358
-- Name: TABLE waiting_for; Type: COMMENT; Schema: public; Owner: clickup
--

COMMENT ON TABLE public.waiting_for IS 'Stores items that are awaiting action from others';


--
-- TOC entry 5403 (class 0 OID 0)
-- Dependencies: 358
-- Name: COLUMN waiting_for.created_on; Type: COMMENT; Schema: public; Owner: clickup
--

COMMENT ON COLUMN public.waiting_for.created_on IS 'Date when the waiting began (user-entered)';


--
-- TOC entry 357 (class 1259 OID 580358)
-- Name: waiting_for_id_seq; Type: SEQUENCE; Schema: public; Owner: clickup
--

ALTER TABLE public.waiting_for ALTER COLUMN id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.waiting_for_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- TOC entry 293 (class 1259 OID 145954)
-- Name: work_assignment; Type: TABLE; Schema: public; Owner: clickup
--

CREATE TABLE public.work_assignment (
    id integer NOT NULL,
    project_id integer NOT NULL,
    developer_email character varying(255) NOT NULL
);


ALTER TABLE public.work_assignment OWNER TO clickup;

--
-- TOC entry 292 (class 1259 OID 145953)
-- Name: work_assignment_id_seq; Type: SEQUENCE; Schema: public; Owner: clickup
--

CREATE SEQUENCE public.work_assignment_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.work_assignment_id_seq OWNER TO clickup;

--
-- TOC entry 5407 (class 0 OID 0)
-- Dependencies: 292
-- Name: work_assignment_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: clickup
--

ALTER SEQUENCE public.work_assignment_id_seq OWNED BY public.work_assignment.id;


--
-- TOC entry 295 (class 1259 OID 145976)
-- Name: work_category; Type: TABLE; Schema: public; Owner: clickup
--

CREATE TABLE public.work_category (
    id integer NOT NULL,
    work_category_name character varying(255) NOT NULL
);


ALTER TABLE public.work_category OWNER TO clickup;

--
-- TOC entry 294 (class 1259 OID 145975)
-- Name: work_category_id_seq; Type: SEQUENCE; Schema: public; Owner: clickup
--

CREATE SEQUENCE public.work_category_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.work_category_id_seq OWNER TO clickup;

--
-- TOC entry 5410 (class 0 OID 0)
-- Dependencies: 294
-- Name: work_category_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: clickup
--

ALTER SEQUENCE public.work_category_id_seq OWNED BY public.work_category.id;


--
-- TOC entry 4463 (class 2604 OID 16444)
-- Name: Timelog id; Type: DEFAULT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public."Timelog" ALTER COLUMN id SET DEFAULT nextval('public."Timelog_id_seq"'::regclass);


--
-- TOC entry 4468 (class 2604 OID 145858)
-- Name: addresses id; Type: DEFAULT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.addresses ALTER COLUMN id SET DEFAULT nextval('public.address_id_seq'::regclass);


--
-- TOC entry 4596 (class 2604 OID 611722)
-- Name: app_versions id; Type: DEFAULT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.app_versions ALTER COLUMN id SET DEFAULT nextval('public.app_versions_id_seq'::regclass);


--
-- TOC entry 4562 (class 2604 OID 152204)
-- Name: audit_logs log_id; Type: DEFAULT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.audit_logs ALTER COLUMN log_id SET DEFAULT nextval('public.audit_logs_log_id_seq'::regclass);


--
-- TOC entry 4530 (class 2604 OID 148877)
-- Name: bid_materials id; Type: DEFAULT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.bid_materials ALTER COLUMN id SET DEFAULT nextval('public.bid_materials_id_seq'::regclass);


--
-- TOC entry 4552 (class 2604 OID 149088)
-- Name: bid_time_estimates id; Type: DEFAULT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.bid_time_estimates ALTER COLUMN id SET DEFAULT nextval('public.bid_time_estimates_id_seq'::regclass);


--
-- TOC entry 4495 (class 2604 OID 580175)
-- Name: color id; Type: DEFAULT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.color ALTER COLUMN id SET DEFAULT nextval('public.color_id_seq'::regclass);


--
-- TOC entry 4631 (class 2604 OID 696667)
-- Name: doc_chunks id; Type: DEFAULT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.doc_chunks ALTER COLUMN id SET DEFAULT nextval('public.doc_chunks_id_seq'::regclass);


--
-- TOC entry 4501 (class 2604 OID 581741)
-- Name: email_archive id; Type: DEFAULT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.email_archive ALTER COLUMN id SET DEFAULT nextval('public.email_archive_id_seq'::regclass);


--
-- TOC entry 4598 (class 2604 OID 642483)
-- Name: email_exclusion_rules id; Type: DEFAULT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.email_exclusion_rules ALTER COLUMN id SET DEFAULT nextval('public.email_exclusion_rules_id_seq'::regclass);


--
-- TOC entry 4647 (class 2604 OID 711112)
-- Name: email_media_links id; Type: DEFAULT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.email_media_links ALTER COLUMN id SET DEFAULT nextval('public.email_media_links_id_seq'::regclass);


--
-- TOC entry 4601 (class 2604 OID 642675)
-- Name: email_review_queue id; Type: DEFAULT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.email_review_queue ALTER COLUMN id SET DEFAULT nextval('public.email_review_queue_id_seq'::regclass);


--
-- TOC entry 4570 (class 2604 OID 166990)
-- Name: estimate_jobs id; Type: DEFAULT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.estimate_jobs ALTER COLUMN id SET DEFAULT nextval('public.estimate_jobs_id_seq'::regclass);


--
-- TOC entry 4567 (class 2604 OID 166975)
-- Name: estimates id; Type: DEFAULT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.estimates ALTER COLUMN id SET DEFAULT nextval('public.estimates_id_seq'::regclass);


--
-- TOC entry 4630 (class 2604 OID 687930)
-- Name: fire_pit_variant_categories id; Type: DEFAULT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.fire_pit_variant_categories ALTER COLUMN id SET DEFAULT nextval('public.fire_pit_variant_categories_id_seq'::regclass);


--
-- TOC entry 4629 (class 2604 OID 687919)
-- Name: fire_pit_variants id; Type: DEFAULT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.fire_pit_variants ALTER COLUMN id SET DEFAULT nextval('public.fire_pit_variants_id_seq'::regclass);


--
-- TOC entry 4619 (class 2604 OID 649857)
-- Name: forecast_periods id; Type: DEFAULT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.forecast_periods ALTER COLUMN id SET DEFAULT nextval('public.forecast_periods_id_seq'::regclass);


--
-- TOC entry 4518 (class 2604 OID 148644)
-- Name: jobs id; Type: DEFAULT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.jobs ALTER COLUMN id SET DEFAULT nextval('public.jobs_id_seq'::regclass);


--
-- TOC entry 4605 (class 2604 OID 649272)
-- Name: media_categories id; Type: DEFAULT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.media_categories ALTER COLUMN id SET DEFAULT nextval('public.media_categories_id_seq'::regclass);


--
-- TOC entry 4607 (class 2604 OID 649347)
-- Name: media_files id; Type: DEFAULT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.media_files ALTER COLUMN id SET DEFAULT nextval('public.media_files_id_seq'::regclass);


--
-- TOC entry 4603 (class 2604 OID 649248)
-- Name: media_types id; Type: DEFAULT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.media_types ALTER COLUMN id SET DEFAULT nextval('public.media_types_id_seq'::regclass);


--
-- TOC entry 4478 (class 2604 OID 145920)
-- Name: payment_status id; Type: DEFAULT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.payment_status ALTER COLUMN id SET DEFAULT nextval('public.payment_status_id_seq'::regclass);


--
-- TOC entry 4481 (class 2604 OID 147040)
-- Name: people employee_id; Type: DEFAULT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.people ALTER COLUMN employee_id SET DEFAULT nextval('public.people_employee_id_seq'::regclass);


--
-- TOC entry 4498 (class 2604 OID 146082)
-- Name: priority id; Type: DEFAULT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.priority ALTER COLUMN id SET DEFAULT nextval('public.priority_id_seq'::regclass);


--
-- TOC entry 4488 (class 2604 OID 145986)
-- Name: product_category id; Type: DEFAULT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.product_category ALTER COLUMN id SET DEFAULT nextval('public.product_category_id_seq'::regclass);


--
-- TOC entry 4535 (class 2604 OID 148897)
-- Name: product_category_supplies id; Type: DEFAULT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.product_category_supplies ALTER COLUMN id SET DEFAULT nextval('public.product_category_supplies_id_seq'::regclass);


--
-- TOC entry 4512 (class 2604 OID 147785)
-- Name: project_assignments id; Type: DEFAULT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.project_assignments ALTER COLUMN id SET DEFAULT nextval('public.project_assignments_id_seq'::regclass);


--
-- TOC entry 4492 (class 2604 OID 146017)
-- Name: project_categories id; Type: DEFAULT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.project_categories ALTER COLUMN id SET DEFAULT nextval('public.project_categories_id_seq'::regclass);


--
-- TOC entry 4491 (class 2604 OID 145993)
-- Name: project_classification id; Type: DEFAULT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.project_classification ALTER COLUMN id SET DEFAULT nextval('public.project_classification_id_seq'::regclass);


--
-- TOC entry 4593 (class 2604 OID 580510)
-- Name: project_contacts id; Type: DEFAULT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.project_contacts ALTER COLUMN id SET DEFAULT nextval('public.project_contacts_id_seq'::regclass);


--
-- TOC entry 4516 (class 2604 OID 148617)
-- Name: project_name_history id; Type: DEFAULT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.project_name_history ALTER COLUMN id SET DEFAULT nextval('public.project_name_history_id_seq'::regclass);


--
-- TOC entry 4473 (class 2604 OID 145906)
-- Name: projects id; Type: DEFAULT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.projects ALTER COLUMN id SET DEFAULT nextval('public.projects_id_seq'::regclass);


--
-- TOC entry 4548 (class 2604 OID 148995)
-- Name: purchase_orders id; Type: DEFAULT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.purchase_orders ALTER COLUMN id SET DEFAULT nextval('public.purchase_orders_id_seq'::regclass);


--
-- TOC entry 4467 (class 2604 OID 166859)
-- Name: quickbooks_customers id; Type: DEFAULT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.quickbooks_customers ALTER COLUMN id SET DEFAULT nextval('public.quickbooks_customers_id_seq'::regclass);


--
-- TOC entry 4524 (class 2604 OID 148866)
-- Name: supplies id; Type: DEFAULT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.supplies ALTER COLUMN id SET DEFAULT nextval('public.supplies_id_seq'::regclass);


--
-- TOC entry 4555 (class 2604 OID 152025)
-- Name: tags id; Type: DEFAULT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.tags ALTER COLUMN id SET DEFAULT nextval('public.tags_id_seq'::regclass);


--
-- TOC entry 4464 (class 2604 OID 16445)
-- Name: task_list_raw id; Type: DEFAULT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.task_list_raw ALTER COLUMN id SET DEFAULT nextval('public.task_list_raw_id_seq'::regclass);


--
-- TOC entry 4559 (class 2604 OID 152038)
-- Name: task_tags id; Type: DEFAULT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.task_tags ALTER COLUMN id SET DEFAULT nextval('public.task_tags_id_seq'::regclass);


--
-- TOC entry 4573 (class 2604 OID 167346)
-- Name: task_time_allocation id; Type: DEFAULT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.task_time_allocation ALTER COLUMN id SET DEFAULT nextval('public.task_time_allocation_id_seq'::regclass);


--
-- TOC entry 4469 (class 2604 OID 145887)
-- Name: task_type id; Type: DEFAULT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.task_type ALTER COLUMN id SET DEFAULT nextval('public.task_type_id_seq'::regclass);


--
-- TOC entry 4626 (class 2604 OID 657091)
-- Name: task_week_plan id; Type: DEFAULT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.task_week_plan ALTER COLUMN id SET DEFAULT nextval('public.task_week_plan_id_seq'::regclass);


--
-- TOC entry 4470 (class 2604 OID 145896)
-- Name: tasks id; Type: DEFAULT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.tasks ALTER COLUMN id SET DEFAULT nextval('public.tasks_id_seq'::regclass);


--
-- TOC entry 4509 (class 2604 OID 146798)
-- Name: time_logs id; Type: DEFAULT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.time_logs ALTER COLUMN id SET DEFAULT nextval('public.time_logs_id_seq'::regclass);


--
-- TOC entry 4499 (class 2604 OID 146096)
-- Name: timers id; Type: DEFAULT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.timers ALTER COLUMN id SET DEFAULT nextval('public.timers_id_seq'::regclass);


--
-- TOC entry 4543 (class 2604 OID 148970)
-- Name: vendor_supplies id; Type: DEFAULT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.vendor_supplies ALTER COLUMN id SET DEFAULT nextval('public.vendor_supplies_id_seq'::regclass);


--
-- TOC entry 4539 (class 2604 OID 148958)
-- Name: vendors id; Type: DEFAULT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.vendors ALTER COLUMN id SET DEFAULT nextval('public.vendors_id_seq'::regclass);


--
-- TOC entry 4486 (class 2604 OID 145957)
-- Name: work_assignment id; Type: DEFAULT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.work_assignment ALTER COLUMN id SET DEFAULT nextval('public.work_assignment_id_seq'::regclass);


--
-- TOC entry 4487 (class 2604 OID 145979)
-- Name: work_category id; Type: DEFAULT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.work_category ALTER COLUMN id SET DEFAULT nextval('public.work_category_id_seq'::regclass);


--
-- TOC entry 4812 (class 2606 OID 580403)
-- Name: actions actions_pkey; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.actions
    ADD CONSTRAINT actions_pkey PRIMARY KEY (id);


--
-- TOC entry 4677 (class 2606 OID 145865)
-- Name: addresses address_pkey; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.addresses
    ADD CONSTRAINT address_pkey PRIMARY KEY (id);


--
-- TOC entry 4830 (class 2606 OID 611729)
-- Name: app_versions app_versions_app_name_key; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.app_versions
    ADD CONSTRAINT app_versions_app_name_key UNIQUE (app_name);


--
-- TOC entry 4832 (class 2606 OID 611727)
-- Name: app_versions app_versions_pkey; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.app_versions
    ADD CONSTRAINT app_versions_pkey PRIMARY KEY (id);


--
-- TOC entry 4776 (class 2606 OID 152209)
-- Name: audit_logs audit_logs_pkey; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.audit_logs
    ADD CONSTRAINT audit_logs_pkey PRIMARY KEY (log_id);


--
-- TOC entry 4749 (class 2606 OID 148882)
-- Name: bid_materials bid_materials_pkey; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.bid_materials
    ADD CONSTRAINT bid_materials_pkey PRIMARY KEY (id);


--
-- TOC entry 4761 (class 2606 OID 149097)
-- Name: bid_time_estimates bid_time_estimates_job_id_unique; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.bid_time_estimates
    ADD CONSTRAINT bid_time_estimates_job_id_unique UNIQUE (job_id);


--
-- TOC entry 4763 (class 2606 OID 149090)
-- Name: bid_time_estimates bid_time_estimates_pkey; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.bid_time_estimates
    ADD CONSTRAINT bid_time_estimates_pkey PRIMARY KEY (id);


--
-- TOC entry 4780 (class 2606 OID 152554)
-- Name: break_even_rates break_even_rates_pkey; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.break_even_rates
    ADD CONSTRAINT break_even_rates_pkey PRIMARY KEY (id);


--
-- TOC entry 4824 (class 2606 OID 580707)
-- Name: call_events call_events_pkey; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.call_events
    ADD CONSTRAINT call_events_pkey PRIMARY KEY (conversation_space_id);


--
-- TOC entry 4720 (class 2606 OID 146046)
-- Name: color color_pkey; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.color
    ADD CONSTRAINT color_pkey PRIMARY KEY (id);


--
-- TOC entry 4799 (class 2606 OID 580307)
-- Name: contact_type contact_type_pkey; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.contact_type
    ADD CONSTRAINT contact_type_pkey PRIMARY KEY (id);


--
-- TOC entry 4801 (class 2606 OID 611792)
-- Name: contacts contacts_email_key; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.contacts
    ADD CONSTRAINT contacts_email_key UNIQUE (email);


--
-- TOC entry 4803 (class 2606 OID 580327)
-- Name: contacts contacts_pkey; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.contacts
    ADD CONSTRAINT contacts_pkey PRIMARY KEY (id);


--
-- TOC entry 4778 (class 2606 OID 152224)
-- Name: current_user_context current_user_context_pkey; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.current_user_context
    ADD CONSTRAINT current_user_context_pkey PRIMARY KEY (session_id);


--
-- TOC entry 4694 (class 2606 OID 145915)
-- Name: customer_type customer_type_pkey; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.customer_type
    ADD CONSTRAINT customer_type_pkey PRIMARY KEY (id);


--
-- TOC entry 4883 (class 2606 OID 696887)
-- Name: description_templates description_templates_pkey; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.description_templates
    ADD CONSTRAINT description_templates_pkey PRIMARY KEY (id);


--
-- TOC entry 4880 (class 2606 OID 696672)
-- Name: doc_chunks doc_chunks_pkey; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.doc_chunks
    ADD CONSTRAINT doc_chunks_pkey PRIMARY KEY (id);


--
-- TOC entry 4729 (class 2606 OID 708455)
-- Name: email_archive email_archive_message_id_unique; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.email_archive
    ADD CONSTRAINT email_archive_message_id_unique UNIQUE (message_id);


--
-- TOC entry 4731 (class 2606 OID 581743)
-- Name: email_archive email_archive_pkey; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.email_archive
    ADD CONSTRAINT email_archive_pkey PRIMARY KEY (id);


--
-- TOC entry 4834 (class 2606 OID 642489)
-- Name: email_exclusion_rules email_exclusion_rules_pkey; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.email_exclusion_rules
    ADD CONSTRAINT email_exclusion_rules_pkey PRIMARY KEY (id);


--
-- TOC entry 4905 (class 2606 OID 711118)
-- Name: email_media_links email_media_links_pkey; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.email_media_links
    ADD CONSTRAINT email_media_links_pkey PRIMARY KEY (id);


--
-- TOC entry 4836 (class 2606 OID 642680)
-- Name: email_review_queue email_review_queue_pkey; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.email_review_queue
    ADD CONSTRAINT email_review_queue_pkey PRIMARY KEY (id);


--
-- TOC entry 4900 (class 2606 OID 696996)
-- Name: estimate_job_options estimate_job_options_estimate_job_id_option_type_id_key; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.estimate_job_options
    ADD CONSTRAINT estimate_job_options_estimate_job_id_option_type_id_key UNIQUE (estimate_job_id, option_type_id);


--
-- TOC entry 4902 (class 2606 OID 696994)
-- Name: estimate_job_options estimate_job_options_pkey; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.estimate_job_options
    ADD CONSTRAINT estimate_job_options_pkey PRIMARY KEY (id);


--
-- TOC entry 4787 (class 2606 OID 166992)
-- Name: estimate_jobs estimate_jobs_pkey; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.estimate_jobs
    ADD CONSTRAINT estimate_jobs_pkey PRIMARY KEY (id);


--
-- TOC entry 4783 (class 2606 OID 166980)
-- Name: estimates estimates_estimate_number_key; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.estimates
    ADD CONSTRAINT estimates_estimate_number_key UNIQUE (estimate_number);


--
-- TOC entry 4785 (class 2606 OID 166978)
-- Name: estimates estimates_pkey; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.estimates
    ADD CONSTRAINT estimates_pkey PRIMARY KEY (id);


--
-- TOC entry 4875 (class 2606 OID 687932)
-- Name: fire_pit_variant_categories fire_pit_variant_categories_pkey; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.fire_pit_variant_categories
    ADD CONSTRAINT fire_pit_variant_categories_pkey PRIMARY KEY (id);


--
-- TOC entry 4877 (class 2606 OID 687934)
-- Name: fire_pit_variant_categories fire_pit_variant_categories_variant_id_product_category_id_key; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.fire_pit_variant_categories
    ADD CONSTRAINT fire_pit_variant_categories_variant_id_product_category_id_key UNIQUE (variant_id, product_category_id);


--
-- TOC entry 4873 (class 2606 OID 687925)
-- Name: fire_pit_variants fire_pit_variants_pkey; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.fire_pit_variants
    ADD CONSTRAINT fire_pit_variants_pkey PRIMARY KEY (id);


--
-- TOC entry 4861 (class 2606 OID 649868)
-- Name: forecast_periods forecast_periods_pkey; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.forecast_periods
    ADD CONSTRAINT forecast_periods_pkey PRIMARY KEY (id);


--
-- TOC entry 4864 (class 2606 OID 649870)
-- Name: forecast_periods forecast_periods_week_start_key; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.forecast_periods
    ADD CONSTRAINT forecast_periods_week_start_key UNIQUE (week_start);


--
-- TOC entry 4704 (class 2606 OID 145946)
-- Name: internal_people internal_people_pkey; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.internal_people
    ADD CONSTRAINT internal_people_pkey PRIMARY KEY (id);


--
-- TOC entry 4745 (class 2606 OID 148650)
-- Name: jobs jobs_pkey; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.jobs
    ADD CONSTRAINT jobs_pkey PRIMARY KEY (id);


--
-- TOC entry 4842 (class 2606 OID 649279)
-- Name: media_categories media_categories_category_name_key; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.media_categories
    ADD CONSTRAINT media_categories_category_name_key UNIQUE (category_name);


--
-- TOC entry 4844 (class 2606 OID 649277)
-- Name: media_categories media_categories_pkey; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.media_categories
    ADD CONSTRAINT media_categories_pkey PRIMARY KEY (id);


--
-- TOC entry 4853 (class 2606 OID 649355)
-- Name: media_files media_files_pkey; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.media_files
    ADD CONSTRAINT media_files_pkey PRIMARY KEY (id);


--
-- TOC entry 4838 (class 2606 OID 649253)
-- Name: media_types media_types_pkey; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.media_types
    ADD CONSTRAINT media_types_pkey PRIMARY KEY (id);


--
-- TOC entry 4840 (class 2606 OID 649255)
-- Name: media_types media_types_type_name_key; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.media_types
    ADD CONSTRAINT media_types_type_name_key UNIQUE (type_name);


--
-- TOC entry 4797 (class 2606 OID 580282)
-- Name: next_actions next_actions_pkey; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.next_actions
    ADD CONSTRAINT next_actions_pkey PRIMARY KEY (id);


--
-- TOC entry 4886 (class 2606 OID 696916)
-- Name: option_types option_types_name_key; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.option_types
    ADD CONSTRAINT option_types_name_key UNIQUE (name);


--
-- TOC entry 4888 (class 2606 OID 696914)
-- Name: option_types option_types_pkey; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.option_types
    ADD CONSTRAINT option_types_pkey PRIMARY KEY (id);


--
-- TOC entry 4891 (class 2606 OID 697286)
-- Name: option_values option_values_option_type_id_value_key; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.option_values
    ADD CONSTRAINT option_values_option_type_id_value_key UNIQUE (option_type_id, value);


--
-- TOC entry 4893 (class 2606 OID 696937)
-- Name: option_values option_values_pkey; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.option_values
    ADD CONSTRAINT option_values_pkey PRIMARY KEY (id);


--
-- TOC entry 4696 (class 2606 OID 145922)
-- Name: payment_status payment_status_pkey; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.payment_status
    ADD CONSTRAINT payment_status_pkey PRIMARY KEY (id);


--
-- TOC entry 4700 (class 2606 OID 145936)
-- Name: people people_pkey; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.people
    ADD CONSTRAINT people_pkey PRIMARY KEY (employee_id);


--
-- TOC entry 4724 (class 2606 OID 146084)
-- Name: priority priority_pkey; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.priority
    ADD CONSTRAINT priority_pkey PRIMARY KEY (id);


--
-- TOC entry 4817 (class 2606 OID 580421)
-- Name: product_category_actions product_category_actions_pkey; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.product_category_actions
    ADD CONSTRAINT product_category_actions_pkey PRIMARY KEY (id);


--
-- TOC entry 4819 (class 2606 OID 580423)
-- Name: product_category_actions product_category_actions_unique; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.product_category_actions
    ADD CONSTRAINT product_category_actions_unique UNIQUE (product_category_id, action_id);


--
-- TOC entry 4896 (class 2606 OID 696963)
-- Name: product_category_option_types product_category_option_types_pkey; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.product_category_option_types
    ADD CONSTRAINT product_category_option_types_pkey PRIMARY KEY (id);


--
-- TOC entry 4898 (class 2606 OID 696965)
-- Name: product_category_option_types product_category_option_types_product_category_id_option_ty_key; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.product_category_option_types
    ADD CONSTRAINT product_category_option_types_product_category_id_option_ty_key UNIQUE (product_category_id, option_type_id);


--
-- TOC entry 4712 (class 2606 OID 145988)
-- Name: product_category product_category_pkey; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.product_category
    ADD CONSTRAINT product_category_pkey PRIMARY KEY (id);


--
-- TOC entry 4751 (class 2606 OID 148901)
-- Name: product_category_supplies product_category_supplies_pkey; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.product_category_supplies
    ADD CONSTRAINT product_category_supplies_pkey PRIMARY KEY (id);


--
-- TOC entry 4857 (class 2606 OID 649754)
-- Name: production_capacity_weekly production_capacity_weekly_pkey; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.production_capacity_weekly
    ADD CONSTRAINT production_capacity_weekly_pkey PRIMARY KEY (id);


--
-- TOC entry 4740 (class 2606 OID 147788)
-- Name: project_assignments project_assignments_pkey; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.project_assignments
    ADD CONSTRAINT project_assignments_pkey PRIMARY KEY (id);


--
-- TOC entry 4718 (class 2606 OID 146019)
-- Name: project_categories project_categories_pkey; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.project_categories
    ADD CONSTRAINT project_categories_pkey PRIMARY KEY (id);


--
-- TOC entry 4714 (class 2606 OID 145995)
-- Name: project_classification project_classification_pkey; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.project_classification
    ADD CONSTRAINT project_classification_pkey PRIMARY KEY (id);


--
-- TOC entry 4822 (class 2606 OID 580513)
-- Name: project_contacts project_contacts_pkey; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.project_contacts
    ADD CONSTRAINT project_contacts_pkey PRIMARY KEY (id);


--
-- TOC entry 4698 (class 2606 OID 145927)
-- Name: project_employee project_employee_pkey; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.project_employee
    ADD CONSTRAINT project_employee_pkey PRIMARY KEY (project_id, employee_id);


--
-- TOC entry 4743 (class 2606 OID 148622)
-- Name: project_name_history project_name_history_pkey; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.project_name_history
    ADD CONSTRAINT project_name_history_pkey PRIMARY KEY (id);


--
-- TOC entry 4690 (class 2606 OID 147900)
-- Name: projects projects_clickup_task_id_key; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.projects
    ADD CONSTRAINT projects_clickup_task_id_key UNIQUE (clickup_task_id);


--
-- TOC entry 4692 (class 2606 OID 145910)
-- Name: projects projects_pkey; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.projects
    ADD CONSTRAINT projects_pkey PRIMARY KEY (id);


--
-- TOC entry 4759 (class 2606 OID 149002)
-- Name: purchase_orders purchase_orders_pkey; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.purchase_orders
    ADD CONSTRAINT purchase_orders_pkey PRIMARY KEY (id);


--
-- TOC entry 4673 (class 2606 OID 166861)
-- Name: quickbooks_customers quickbooks_customers_pkey; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.quickbooks_customers
    ADD CONSTRAINT quickbooks_customers_pkey PRIMARY KEY (id);


--
-- TOC entry 4855 (class 2606 OID 649657)
-- Name: sms_sync_state sms_sync_state_pkey; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.sms_sync_state
    ADD CONSTRAINT sms_sync_state_pkey PRIMARY KEY (id);


--
-- TOC entry 4706 (class 2606 OID 145952)
-- Name: status status_pkey; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.status
    ADD CONSTRAINT status_pkey PRIMARY KEY (id);


--
-- TOC entry 4747 (class 2606 OID 148872)
-- Name: supplies supplies_pkey; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.supplies
    ADD CONSTRAINT supplies_pkey PRIMARY KEY (id);


--
-- TOC entry 4766 (class 2606 OID 152033)
-- Name: tags tags_name_key; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.tags
    ADD CONSTRAINT tags_name_key UNIQUE (name);


--
-- TOC entry 4768 (class 2606 OID 152031)
-- Name: tags tags_pkey; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.tags
    ADD CONSTRAINT tags_pkey PRIMARY KEY (id);


--
-- TOC entry 4722 (class 2606 OID 146066)
-- Name: task_assignments task_assignments_pkey; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.task_assignments
    ADD CONSTRAINT task_assignments_pkey PRIMARY KEY (task_id, employee_id);


--
-- TOC entry 4866 (class 2606 OID 657038)
-- Name: task_overruns task_forecasts_pkey; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.task_overruns
    ADD CONSTRAINT task_forecasts_pkey PRIMARY KEY (task_id);


--
-- TOC entry 4669 (class 2606 OID 16447)
-- Name: task_list_raw task_list_raw_pkey; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.task_list_raw
    ADD CONSTRAINT task_list_raw_pkey PRIMARY KEY ("Task ID");


--
-- TOC entry 4772 (class 2606 OID 152041)
-- Name: task_tags task_tags_pkey; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.task_tags
    ADD CONSTRAINT task_tags_pkey PRIMARY KEY (id);


--
-- TOC entry 4774 (class 2606 OID 152043)
-- Name: task_tags task_tags_unique; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.task_tags
    ADD CONSTRAINT task_tags_unique UNIQUE (task_id, tag_id);


--
-- TOC entry 4791 (class 2606 OID 167351)
-- Name: task_time_allocation task_time_allocation_pkey; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.task_time_allocation
    ADD CONSTRAINT task_time_allocation_pkey PRIMARY KEY (id);


--
-- TOC entry 4793 (class 2606 OID 167353)
-- Name: task_time_allocation task_time_allocation_task_id_employee_id_key; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.task_time_allocation
    ADD CONSTRAINT task_time_allocation_task_id_employee_id_key UNIQUE (task_id, employee_id);


--
-- TOC entry 4680 (class 2606 OID 145891)
-- Name: task_type task_type_pkey; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.task_type
    ADD CONSTRAINT task_type_pkey PRIMARY KEY (id);


--
-- TOC entry 4869 (class 2606 OID 657096)
-- Name: task_week_plan task_week_plan_pkey; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.task_week_plan
    ADD CONSTRAINT task_week_plan_pkey PRIMARY KEY (id);


--
-- TOC entry 4871 (class 2606 OID 657098)
-- Name: task_week_plan task_week_plan_task_id_cycle_anchor_key; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.task_week_plan
    ADD CONSTRAINT task_week_plan_task_id_cycle_anchor_key UNIQUE (task_id, cycle_anchor);


--
-- TOC entry 4685 (class 2606 OID 147902)
-- Name: tasks tasks_clickup_task_id_key; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.tasks
    ADD CONSTRAINT tasks_clickup_task_id_key UNIQUE (clickup_task_id);


--
-- TOC entry 4687 (class 2606 OID 145898)
-- Name: tasks tasks_pkey; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.tasks
    ADD CONSTRAINT tasks_pkey PRIMARY KEY (id);


--
-- TOC entry 4828 (class 2606 OID 580793)
-- Name: text_messages text_messages_pkey; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.text_messages
    ADD CONSTRAINT text_messages_pkey PRIMARY KEY (message_id);


--
-- TOC entry 4665 (class 2606 OID 16448)
-- Name: Timelog time_entry_id_pk; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public."Timelog"
    ADD CONSTRAINT time_entry_id_pk PRIMARY KEY ("Time Entry ID");


--
-- TOC entry 4667 (class 2606 OID 16449)
-- Name: Timelog time_entry_id_unique; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public."Timelog"
    ADD CONSTRAINT time_entry_id_unique UNIQUE ("Time Entry ID");


--
-- TOC entry 4738 (class 2606 OID 146800)
-- Name: time_logs time_logs_pkey; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.time_logs
    ADD CONSTRAINT time_logs_pkey PRIMARY KEY (id);


--
-- TOC entry 4716 (class 2606 OID 146007)
-- Name: timer_sessions timer_sessions_pkey; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.timer_sessions
    ADD CONSTRAINT timer_sessions_pkey PRIMARY KEY (id);


--
-- TOC entry 4726 (class 2606 OID 146100)
-- Name: timers timers_pkey; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.timers
    ADD CONSTRAINT timers_pkey PRIMARY KEY (id);


--
-- TOC entry 4702 (class 2606 OID 146720)
-- Name: people unique_email; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.people
    ADD CONSTRAINT unique_email UNIQUE (email);


--
-- TOC entry 4671 (class 2606 OID 16450)
-- Name: task_list_raw unique_task-id; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.task_list_raw
    ADD CONSTRAINT "unique_task-id" UNIQUE ("Task ID");


--
-- TOC entry 4859 (class 2606 OID 649756)
-- Name: production_capacity_weekly uq_capacity; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.production_capacity_weekly
    ADD CONSTRAINT uq_capacity UNIQUE (employee_id, week_start);


--
-- TOC entry 4675 (class 2606 OID 166869)
-- Name: quickbooks_customers uq_quickbooks_id; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.quickbooks_customers
    ADD CONSTRAINT uq_quickbooks_id UNIQUE (quickbooks_id);


--
-- TOC entry 4736 (class 2606 OID 146783)
-- Name: user_timers user_timers_pkey; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.user_timers
    ADD CONSTRAINT user_timers_pkey PRIMARY KEY (email);


--
-- TOC entry 4755 (class 2606 OID 148977)
-- Name: vendor_supplies vendor_supplies_pkey; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.vendor_supplies
    ADD CONSTRAINT vendor_supplies_pkey PRIMARY KEY (id);


--
-- TOC entry 4757 (class 2606 OID 148979)
-- Name: vendor_supplies vendor_supplies_vendor_id_supply_id_key; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.vendor_supplies
    ADD CONSTRAINT vendor_supplies_vendor_id_supply_id_key UNIQUE (vendor_id, supply_id);


--
-- TOC entry 4753 (class 2606 OID 148965)
-- Name: vendors vendors_pkey; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.vendors
    ADD CONSTRAINT vendors_pkey PRIMARY KEY (id);


--
-- TOC entry 4810 (class 2606 OID 580368)
-- Name: waiting_for waiting_for_pkey; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.waiting_for
    ADD CONSTRAINT waiting_for_pkey PRIMARY KEY (id);


--
-- TOC entry 4708 (class 2606 OID 145959)
-- Name: work_assignment work_assignment_pkey; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.work_assignment
    ADD CONSTRAINT work_assignment_pkey PRIMARY KEY (id);


--
-- TOC entry 4710 (class 2606 OID 145981)
-- Name: work_category work_category_pkey; Type: CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.work_category
    ADD CONSTRAINT work_category_pkey PRIMARY KEY (id);


--
-- TOC entry 4878 (class 1259 OID 696674)
-- Name: doc_chunks_ivfflat; Type: INDEX; Schema: public; Owner: clickup
--

CREATE INDEX doc_chunks_ivfflat ON public.doc_chunks USING ivfflat (embedding public.vector_cosine_ops) WITH (lists='100');


--
-- TOC entry 4881 (class 1259 OID 696673)
-- Name: doc_unique; Type: INDEX; Schema: public; Owner: clickup
--

CREATE UNIQUE INDEX doc_unique ON public.doc_chunks USING btree (file_id, chunk_no);


--
-- TOC entry 4727 (class 1259 OID 708457)
-- Name: email_archive_date_idx; Type: INDEX; Schema: public; Owner: clickup
--

CREATE INDEX email_archive_date_idx ON public.email_archive USING btree (date_ts);


--
-- TOC entry 4732 (class 1259 OID 708456)
-- Name: email_archive_thread_idx; Type: INDEX; Schema: public; Owner: clickup
--

CREATE INDEX email_archive_thread_idx ON public.email_archive USING btree (thread_id);


--
-- TOC entry 4663 (class 1259 OID 145760)
-- Name: fki_task_id_fk; Type: INDEX; Schema: public; Owner: clickup
--

CREATE INDEX fki_task_id_fk ON public."Timelog" USING btree ("Task ID");


--
-- TOC entry 4862 (class 1259 OID 649871)
-- Name: forecast_periods_week_start_idx; Type: INDEX; Schema: public; Owner: clickup
--

CREATE INDEX forecast_periods_week_start_idx ON public.forecast_periods USING btree (week_start);


--
-- TOC entry 4813 (class 1259 OID 580444)
-- Name: idx_actions_name; Type: INDEX; Schema: public; Owner: clickup
--

CREATE INDEX idx_actions_name ON public.actions USING btree (name);


--
-- TOC entry 4781 (class 1259 OID 152565)
-- Name: idx_break_even_rates_month; Type: INDEX; Schema: public; Owner: clickup
--

CREATE UNIQUE INDEX idx_break_even_rates_month ON public.break_even_rates USING btree (rate_month);


--
-- TOC entry 4804 (class 1259 OID 580348)
-- Name: idx_contacts_company_id; Type: INDEX; Schema: public; Owner: clickup
--

CREATE INDEX idx_contacts_company_id ON public.contacts USING btree (company_id);


--
-- TOC entry 4805 (class 1259 OID 580349)
-- Name: idx_contacts_contact_type_id; Type: INDEX; Schema: public; Owner: clickup
--

CREATE INDEX idx_contacts_contact_type_id ON public.contacts USING btree (contact_type_id);


--
-- TOC entry 4806 (class 1259 OID 580350)
-- Name: idx_contacts_email; Type: INDEX; Schema: public; Owner: clickup
--

CREATE INDEX idx_contacts_email ON public.contacts USING btree (email);


--
-- TOC entry 4884 (class 1259 OID 697040)
-- Name: idx_description_templates_product_category_id; Type: INDEX; Schema: public; Owner: clickup
--

CREATE INDEX idx_description_templates_product_category_id ON public.description_templates USING btree (product_category_id);


--
-- TOC entry 4733 (class 1259 OID 649491)
-- Name: idx_email_review_status; Type: INDEX; Schema: public; Owner: clickup
--

CREATE INDEX idx_email_review_status ON public.email_archive USING btree (human_reviewed, review_priority) WHERE (human_reviewed = false);


--
-- TOC entry 4903 (class 1259 OID 697043)
-- Name: idx_estimate_job_options_estimate_job_id; Type: INDEX; Schema: public; Owner: clickup
--

CREATE INDEX idx_estimate_job_options_estimate_job_id ON public.estimate_job_options USING btree (estimate_job_id);


--
-- TOC entry 4845 (class 1259 OID 649410)
-- Name: idx_media_files_created_at; Type: INDEX; Schema: public; Owner: clickup
--

CREATE INDEX idx_media_files_created_at ON public.media_files USING btree (created_at);


--
-- TOC entry 4846 (class 1259 OID 649406)
-- Name: idx_media_files_job_id; Type: INDEX; Schema: public; Owner: clickup
--

CREATE INDEX idx_media_files_job_id ON public.media_files USING btree (job_id);


--
-- TOC entry 4847 (class 1259 OID 649408)
-- Name: idx_media_files_media_category; Type: INDEX; Schema: public; Owner: clickup
--

CREATE INDEX idx_media_files_media_category ON public.media_files USING btree (media_category_id);


--
-- TOC entry 4848 (class 1259 OID 649407)
-- Name: idx_media_files_media_type; Type: INDEX; Schema: public; Owner: clickup
--

CREATE INDEX idx_media_files_media_type ON public.media_files USING btree (media_type_id);


--
-- TOC entry 4849 (class 1259 OID 649405)
-- Name: idx_media_files_product_category_id; Type: INDEX; Schema: public; Owner: clickup
--

CREATE INDEX idx_media_files_product_category_id ON public.media_files USING btree (product_category_id);


--
-- TOC entry 4850 (class 1259 OID 649404)
-- Name: idx_media_files_project_id; Type: INDEX; Schema: public; Owner: clickup
--

CREATE INDEX idx_media_files_project_id ON public.media_files USING btree (project_id);


--
-- TOC entry 4851 (class 1259 OID 649411)
-- Name: idx_media_files_tags; Type: INDEX; Schema: public; Owner: clickup
--

CREATE INDEX idx_media_files_tags ON public.media_files USING gin (tags);


--
-- TOC entry 4794 (class 1259 OID 580357)
-- Name: idx_next_actions_contact_id; Type: INDEX; Schema: public; Owner: clickup
--

CREATE INDEX idx_next_actions_contact_id ON public.next_actions USING btree (contact_id);


--
-- TOC entry 4795 (class 1259 OID 580298)
-- Name: idx_next_actions_project_id; Type: INDEX; Schema: public; Owner: clickup
--

CREATE INDEX idx_next_actions_project_id ON public.next_actions USING btree (project_id);


--
-- TOC entry 4889 (class 1259 OID 697041)
-- Name: idx_option_values_option_type_id; Type: INDEX; Schema: public; Owner: clickup
--

CREATE INDEX idx_option_values_option_type_id ON public.option_values USING btree (option_type_id);


--
-- TOC entry 4814 (class 1259 OID 580446)
-- Name: idx_product_category_actions_action_id; Type: INDEX; Schema: public; Owner: clickup
--

CREATE INDEX idx_product_category_actions_action_id ON public.product_category_actions USING btree (action_id);


--
-- TOC entry 4815 (class 1259 OID 580445)
-- Name: idx_product_category_actions_product_category_id; Type: INDEX; Schema: public; Owner: clickup
--

CREATE INDEX idx_product_category_actions_product_category_id ON public.product_category_actions USING btree (product_category_id);


--
-- TOC entry 4894 (class 1259 OID 697042)
-- Name: idx_product_category_option_types_product_category_id; Type: INDEX; Schema: public; Owner: clickup
--

CREATE INDEX idx_product_category_option_types_product_category_id ON public.product_category_option_types USING btree (product_category_id);


--
-- TOC entry 4741 (class 1259 OID 148623)
-- Name: idx_project_name_history_old_name; Type: INDEX; Schema: public; Owner: clickup
--

CREATE INDEX idx_project_name_history_old_name ON public.project_name_history USING btree (old_name);


--
-- TOC entry 4688 (class 1259 OID 146836)
-- Name: idx_projects_id; Type: INDEX; Schema: public; Owner: clickup
--

CREATE INDEX idx_projects_id ON public.projects USING btree (id);


--
-- TOC entry 4764 (class 1259 OID 152056)
-- Name: idx_tags_name; Type: INDEX; Schema: public; Owner: clickup
--

CREATE INDEX idx_tags_name ON public.tags USING btree (name);


--
-- TOC entry 4769 (class 1259 OID 152055)
-- Name: idx_task_tags_tag_id; Type: INDEX; Schema: public; Owner: clickup
--

CREATE INDEX idx_task_tags_tag_id ON public.task_tags USING btree (tag_id);


--
-- TOC entry 4770 (class 1259 OID 152054)
-- Name: idx_task_tags_task_id; Type: INDEX; Schema: public; Owner: clickup
--

CREATE INDEX idx_task_tags_task_id ON public.task_tags USING btree (task_id);


--
-- TOC entry 4788 (class 1259 OID 167375)
-- Name: idx_task_time_allocation_employee_id; Type: INDEX; Schema: public; Owner: clickup
--

CREATE INDEX idx_task_time_allocation_employee_id ON public.task_time_allocation USING btree (employee_id);


--
-- TOC entry 4789 (class 1259 OID 167374)
-- Name: idx_task_time_allocation_task_id; Type: INDEX; Schema: public; Owner: clickup
--

CREATE INDEX idx_task_time_allocation_task_id ON public.task_time_allocation USING btree (task_id);


--
-- TOC entry 4678 (class 1259 OID 146835)
-- Name: idx_task_type_id; Type: INDEX; Schema: public; Owner: clickup
--

CREATE INDEX idx_task_type_id ON public.task_type USING btree (id);


--
-- TOC entry 4681 (class 1259 OID 146832)
-- Name: idx_tasks_id; Type: INDEX; Schema: public; Owner: clickup
--

CREATE INDEX idx_tasks_id ON public.tasks USING btree (id);


--
-- TOC entry 4682 (class 1259 OID 146834)
-- Name: idx_tasks_project_id; Type: INDEX; Schema: public; Owner: clickup
--

CREATE INDEX idx_tasks_project_id ON public.tasks USING btree (project_id);


--
-- TOC entry 4683 (class 1259 OID 146833)
-- Name: idx_tasks_task_type_id; Type: INDEX; Schema: public; Owner: clickup
--

CREATE INDEX idx_tasks_task_type_id ON public.tasks USING btree (task_type_id);


--
-- TOC entry 4734 (class 1259 OID 649492)
-- Name: idx_thread_confidence; Type: INDEX; Schema: public; Owner: clickup
--

CREATE INDEX idx_thread_confidence ON public.email_archive USING btree (thread_id, human_reviewed, confidence_score) WHERE (thread_id IS NOT NULL);


--
-- TOC entry 4867 (class 1259 OID 657104)
-- Name: idx_twp_cycle; Type: INDEX; Schema: public; Owner: clickup
--

CREATE INDEX idx_twp_cycle ON public.task_week_plan USING btree (cycle_anchor, cycle_week);


--
-- TOC entry 4807 (class 1259 OID 580390)
-- Name: idx_waiting_for_contact_id; Type: INDEX; Schema: public; Owner: clickup
--

CREATE INDEX idx_waiting_for_contact_id ON public.waiting_for USING btree (contact_id);


--
-- TOC entry 4808 (class 1259 OID 580389)
-- Name: idx_waiting_for_project_id; Type: INDEX; Schema: public; Owner: clickup
--

CREATE INDEX idx_waiting_for_project_id ON public.waiting_for USING btree (project_id);


--
-- TOC entry 4820 (class 1259 OID 580529)
-- Name: project_contact_uniq; Type: INDEX; Schema: public; Owner: clickup
--

CREATE UNIQUE INDEX project_contact_uniq ON public.project_contacts USING btree (project_id, contact_id);


--
-- TOC entry 4825 (class 1259 OID 649589)
-- Name: text_messages_message_id_key; Type: INDEX; Schema: public; Owner: clickup
--

CREATE UNIQUE INDEX text_messages_message_id_key ON public.text_messages USING btree (message_id);


--
-- TOC entry 4826 (class 1259 OID 649590)
-- Name: text_messages_message_id_uk; Type: INDEX; Schema: public; Owner: clickup
--

CREATE UNIQUE INDEX text_messages_message_id_uk ON public.text_messages USING btree (message_id);


--
-- TOC entry 4906 (class 1259 OID 711129)
-- Name: uq_email_media; Type: INDEX; Schema: public; Owner: clickup
--

CREATE UNIQUE INDEX uq_email_media ON public.email_media_links USING btree (email_id, media_file_id);


--
-- TOC entry 5036 (class 2620 OID 148625)
-- Name: projects project_name_change_trigger; Type: TRIGGER; Schema: public; Owner: clickup
--

CREATE TRIGGER project_name_change_trigger AFTER UPDATE OF name ON public.projects FOR EACH ROW EXECUTE FUNCTION public.log_project_name_change();


--
-- TOC entry 5037 (class 2620 OID 167382)
-- Name: task_assignments task_assignment_change; Type: TRIGGER; Schema: public; Owner: clickup
--

CREATE TRIGGER task_assignment_change AFTER INSERT OR DELETE OR UPDATE ON public.task_assignments FOR EACH STATEMENT EXECUTE FUNCTION public.trigger_update_time_allocation();


--
-- TOC entry 5034 (class 2620 OID 152070)
-- Name: tasks task_status_change_trigger; Type: TRIGGER; Schema: public; Owner: clickup
--

CREATE TRIGGER task_status_change_trigger BEFORE UPDATE OF status_id ON public.tasks FOR EACH ROW EXECUTE FUNCTION public.log_task_completion();


--
-- TOC entry 5035 (class 2620 OID 167384)
-- Name: tasks tasks_estimate_change; Type: TRIGGER; Schema: public; Owner: clickup
--

CREATE TRIGGER tasks_estimate_change AFTER UPDATE OF time_estimate_seconds ON public.tasks FOR EACH STATEMENT EXECUTE FUNCTION public.trigger_update_time_allocation();


--
-- TOC entry 5038 (class 2620 OID 167383)
-- Name: time_logs time_logs_change; Type: TRIGGER; Schema: public; Owner: clickup
--

CREATE TRIGGER time_logs_change AFTER INSERT OR DELETE OR UPDATE ON public.time_logs FOR EACH STATEMENT EXECUTE FUNCTION public.trigger_update_time_allocation();


--
-- TOC entry 5040 (class 2620 OID 562042)
-- Name: estimates update_estimates_last_updated; Type: TRIGGER; Schema: public; Owner: clickup
--

CREATE TRIGGER update_estimates_last_updated BEFORE UPDATE ON public.estimates FOR EACH ROW EXECUTE FUNCTION public.update_estimates_timestamp();


--
-- TOC entry 5041 (class 2620 OID 649413)
-- Name: media_files update_media_files_last_updated; Type: TRIGGER; Schema: public; Owner: clickup
--

CREATE TRIGGER update_media_files_last_updated BEFORE UPDATE ON public.media_files FOR EACH ROW EXECUTE FUNCTION public.update_media_files_timestamp();


--
-- TOC entry 5039 (class 2620 OID 148951)
-- Name: supplies update_supplies_last_updated; Type: TRIGGER; Schema: public; Owner: clickup
--

CREATE TRIGGER update_supplies_last_updated BEFORE UPDATE ON public.supplies FOR EACH ROW EXECUTE FUNCTION public.update_supplies_timestamp();


--
-- TOC entry 4991 (class 2606 OID 580404)
-- Name: actions actions_created_by_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.actions
    ADD CONSTRAINT actions_created_by_user_id_fkey FOREIGN KEY (created_by_user_id) REFERENCES public.people(employee_id);


--
-- TOC entry 4992 (class 2606 OID 580409)
-- Name: actions actions_modified_by_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.actions
    ADD CONSTRAINT actions_modified_by_user_id_fkey FOREIGN KEY (modified_by_user_id) REFERENCES public.people(employee_id);


--
-- TOC entry 4960 (class 2606 OID 152210)
-- Name: audit_logs audit_logs_changed_by_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.audit_logs
    ADD CONSTRAINT audit_logs_changed_by_user_id_fkey FOREIGN KEY (changed_by_user_id) REFERENCES public.people(employee_id);


--
-- TOC entry 4943 (class 2606 OID 148883)
-- Name: bid_materials bid_materials_job_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.bid_materials
    ADD CONSTRAINT bid_materials_job_id_fkey FOREIGN KEY (job_id) REFERENCES public.jobs(id) ON DELETE CASCADE;


--
-- TOC entry 4944 (class 2606 OID 148888)
-- Name: bid_materials bid_materials_supply_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.bid_materials
    ADD CONSTRAINT bid_materials_supply_id_fkey FOREIGN KEY (supply_id) REFERENCES public.supplies(id);


--
-- TOC entry 4953 (class 2606 OID 149091)
-- Name: bid_time_estimates bid_time_estimates_job_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.bid_time_estimates
    ADD CONSTRAINT bid_time_estimates_job_id_fkey FOREIGN KEY (job_id) REFERENCES public.jobs(id);


--
-- TOC entry 4961 (class 2606 OID 152555)
-- Name: break_even_rates break_even_rates_created_by_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.break_even_rates
    ADD CONSTRAINT break_even_rates_created_by_user_id_fkey FOREIGN KEY (created_by_user_id) REFERENCES public.people(employee_id);


--
-- TOC entry 4962 (class 2606 OID 152560)
-- Name: break_even_rates break_even_rates_modified_by_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.break_even_rates
    ADD CONSTRAINT break_even_rates_modified_by_user_id_fkey FOREIGN KEY (modified_by_user_id) REFERENCES public.people(employee_id);


--
-- TOC entry 4980 (class 2606 OID 580308)
-- Name: contact_type contact_type_created_by_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.contact_type
    ADD CONSTRAINT contact_type_created_by_user_id_fkey FOREIGN KEY (created_by_user_id) REFERENCES public.people(employee_id);


--
-- TOC entry 4981 (class 2606 OID 580313)
-- Name: contact_type contact_type_modified_by_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.contact_type
    ADD CONSTRAINT contact_type_modified_by_user_id_fkey FOREIGN KEY (modified_by_user_id) REFERENCES public.people(employee_id);


--
-- TOC entry 4982 (class 2606 OID 580328)
-- Name: contacts contacts_company_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.contacts
    ADD CONSTRAINT contacts_company_id_fkey FOREIGN KEY (company_id) REFERENCES public.quickbooks_customers(id) ON DELETE SET NULL;


--
-- TOC entry 4983 (class 2606 OID 580333)
-- Name: contacts contacts_contact_type_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.contacts
    ADD CONSTRAINT contacts_contact_type_id_fkey FOREIGN KEY (contact_type_id) REFERENCES public.contact_type(id) ON DELETE SET NULL;


--
-- TOC entry 4984 (class 2606 OID 580338)
-- Name: contacts contacts_created_by_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.contacts
    ADD CONSTRAINT contacts_created_by_user_id_fkey FOREIGN KEY (created_by_user_id) REFERENCES public.people(employee_id);


--
-- TOC entry 4985 (class 2606 OID 580343)
-- Name: contacts contacts_modified_by_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.contacts
    ADD CONSTRAINT contacts_modified_by_user_id_fkey FOREIGN KEY (modified_by_user_id) REFERENCES public.people(employee_id);


--
-- TOC entry 5017 (class 2606 OID 696893)
-- Name: description_templates description_templates_created_by_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.description_templates
    ADD CONSTRAINT description_templates_created_by_user_id_fkey FOREIGN KEY (created_by_user_id) REFERENCES public.people(employee_id);


--
-- TOC entry 5018 (class 2606 OID 696898)
-- Name: description_templates description_templates_modified_by_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.description_templates
    ADD CONSTRAINT description_templates_modified_by_user_id_fkey FOREIGN KEY (modified_by_user_id) REFERENCES public.people(employee_id);


--
-- TOC entry 5019 (class 2606 OID 696888)
-- Name: description_templates description_templates_product_category_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.description_templates
    ADD CONSTRAINT description_templates_product_category_id_fkey FOREIGN KEY (product_category_id) REFERENCES public.product_category(id);


--
-- TOC entry 5000 (class 2606 OID 642490)
-- Name: email_exclusion_rules email_exclusion_rules_created_by_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.email_exclusion_rules
    ADD CONSTRAINT email_exclusion_rules_created_by_user_id_fkey FOREIGN KEY (created_by_user_id) REFERENCES public.people(employee_id);


--
-- TOC entry 5032 (class 2606 OID 711119)
-- Name: email_media_links email_media_links_email_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.email_media_links
    ADD CONSTRAINT email_media_links_email_id_fkey FOREIGN KEY (email_id) REFERENCES public.email_archive(id) ON DELETE CASCADE;


--
-- TOC entry 5033 (class 2606 OID 711124)
-- Name: email_media_links email_media_links_media_file_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.email_media_links
    ADD CONSTRAINT email_media_links_media_file_id_fkey FOREIGN KEY (media_file_id) REFERENCES public.media_files(id) ON DELETE CASCADE;


--
-- TOC entry 5001 (class 2606 OID 642681)
-- Name: email_review_queue email_review_queue_email_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.email_review_queue
    ADD CONSTRAINT email_review_queue_email_id_fkey FOREIGN KEY (email_id) REFERENCES public.email_archive(id);


--
-- TOC entry 5002 (class 2606 OID 642696)
-- Name: email_review_queue email_review_queue_final_project_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.email_review_queue
    ADD CONSTRAINT email_review_queue_final_project_id_fkey FOREIGN KEY (final_project_id) REFERENCES public.projects(id);


--
-- TOC entry 5003 (class 2606 OID 642691)
-- Name: email_review_queue email_review_queue_reviewed_by_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.email_review_queue
    ADD CONSTRAINT email_review_queue_reviewed_by_user_id_fkey FOREIGN KEY (reviewed_by_user_id) REFERENCES public.people(employee_id);


--
-- TOC entry 5004 (class 2606 OID 642686)
-- Name: email_review_queue email_review_queue_suggested_project_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.email_review_queue
    ADD CONSTRAINT email_review_queue_suggested_project_id_fkey FOREIGN KEY (suggested_project_id) REFERENCES public.projects(id);


--
-- TOC entry 5029 (class 2606 OID 697007)
-- Name: estimate_job_options estimate_job_options_created_by_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.estimate_job_options
    ADD CONSTRAINT estimate_job_options_created_by_user_id_fkey FOREIGN KEY (created_by_user_id) REFERENCES public.people(employee_id);


--
-- TOC entry 5030 (class 2606 OID 696997)
-- Name: estimate_job_options estimate_job_options_estimate_job_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.estimate_job_options
    ADD CONSTRAINT estimate_job_options_estimate_job_id_fkey FOREIGN KEY (estimate_job_id) REFERENCES public.estimate_jobs(id) ON DELETE CASCADE;


--
-- TOC entry 5031 (class 2606 OID 697002)
-- Name: estimate_job_options estimate_job_options_option_type_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.estimate_job_options
    ADD CONSTRAINT estimate_job_options_option_type_id_fkey FOREIGN KEY (option_type_id) REFERENCES public.option_types(id);


--
-- TOC entry 4967 (class 2606 OID 697014)
-- Name: estimate_jobs estimate_jobs_created_by_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.estimate_jobs
    ADD CONSTRAINT estimate_jobs_created_by_user_id_fkey FOREIGN KEY (created_by_user_id) REFERENCES public.people(employee_id);


--
-- TOC entry 4968 (class 2606 OID 562031)
-- Name: estimate_jobs estimate_jobs_estimate_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.estimate_jobs
    ADD CONSTRAINT estimate_jobs_estimate_id_fkey FOREIGN KEY (estimate_id) REFERENCES public.estimates(id) ON DELETE RESTRICT;


--
-- TOC entry 4969 (class 2606 OID 562036)
-- Name: estimate_jobs estimate_jobs_job_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.estimate_jobs
    ADD CONSTRAINT estimate_jobs_job_id_fkey FOREIGN KEY (job_id) REFERENCES public.jobs(id) ON DELETE RESTRICT;


--
-- TOC entry 4970 (class 2606 OID 697019)
-- Name: estimate_jobs estimate_jobs_modified_by_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.estimate_jobs
    ADD CONSTRAINT estimate_jobs_modified_by_user_id_fkey FOREIGN KEY (modified_by_user_id) REFERENCES public.people(employee_id);


--
-- TOC entry 4963 (class 2606 OID 562016)
-- Name: estimates estimates_created_by_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.estimates
    ADD CONSTRAINT estimates_created_by_user_id_fkey FOREIGN KEY (created_by_user_id) REFERENCES public.people(employee_id);


--
-- TOC entry 4964 (class 2606 OID 562011)
-- Name: estimates estimates_modified_by_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.estimates
    ADD CONSTRAINT estimates_modified_by_user_id_fkey FOREIGN KEY (modified_by_user_id) REFERENCES public.people(employee_id);


--
-- TOC entry 4965 (class 2606 OID 166981)
-- Name: estimates estimates_project_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.estimates
    ADD CONSTRAINT estimates_project_id_fkey FOREIGN KEY (project_id) REFERENCES public.projects(id) ON DELETE CASCADE;


--
-- TOC entry 4966 (class 2606 OID 561994)
-- Name: estimates estimates_status_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.estimates
    ADD CONSTRAINT estimates_status_id_fkey FOREIGN KEY (status_id) REFERENCES public.status(id);


--
-- TOC entry 5015 (class 2606 OID 687940)
-- Name: fire_pit_variant_categories fire_pit_variant_categories_product_category_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.fire_pit_variant_categories
    ADD CONSTRAINT fire_pit_variant_categories_product_category_id_fkey FOREIGN KEY (product_category_id) REFERENCES public.product_category(id) ON DELETE CASCADE;


--
-- TOC entry 5016 (class 2606 OID 687935)
-- Name: fire_pit_variant_categories fire_pit_variant_categories_variant_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.fire_pit_variant_categories
    ADD CONSTRAINT fire_pit_variant_categories_variant_id_fkey FOREIGN KEY (variant_id) REFERENCES public.fire_pit_variants(id) ON DELETE CASCADE;


--
-- TOC entry 4915 (class 2606 OID 146052)
-- Name: projects fk_address_id; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.projects
    ADD CONSTRAINT fk_address_id FOREIGN KEY (address_id) REFERENCES public.addresses(id) NOT VALID;


--
-- TOC entry 4909 (class 2606 OID 147511)
-- Name: tasks fk_assignee; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.tasks
    ADD CONSTRAINT fk_assignee FOREIGN KEY (assignee) REFERENCES public.people(employee_id);


--
-- TOC entry 4916 (class 2606 OID 146047)
-- Name: projects fk_concrete_color_id; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.projects
    ADD CONSTRAINT fk_concrete_color_id FOREIGN KEY (concrete_color_id) REFERENCES public.color(id) NOT VALID;


--
-- TOC entry 4908 (class 2606 OID 167264)
-- Name: quickbooks_customers fk_customer_type; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.quickbooks_customers
    ADD CONSTRAINT fk_customer_type FOREIGN KEY (customer_type_id) REFERENCES public.customer_type(id) ON DELETE SET NULL;


--
-- TOC entry 4910 (class 2606 OID 148656)
-- Name: tasks fk_job; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.tasks
    ADD CONSTRAINT fk_job FOREIGN KEY (job_id) REFERENCES public.jobs(id) ON DELETE CASCADE;


--
-- TOC entry 4911 (class 2606 OID 146085)
-- Name: tasks fk_priority_id; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.tasks
    ADD CONSTRAINT fk_priority_id FOREIGN KEY (priority_id) REFERENCES public.priority(id) NOT VALID;


--
-- TOC entry 4917 (class 2606 OID 146030)
-- Name: projects fk_product_category_id; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.projects
    ADD CONSTRAINT fk_product_category_id FOREIGN KEY (product_category_id) REFERENCES public.product_category(id) NOT VALID;


--
-- TOC entry 4923 (class 2606 OID 145970)
-- Name: work_assignment fk_project; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.work_assignment
    ADD CONSTRAINT fk_project FOREIGN KEY (project_id) REFERENCES public.projects(id);


--
-- TOC entry 4929 (class 2606 OID 146509)
-- Name: email_archive fk_project; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.email_archive
    ADD CONSTRAINT fk_project FOREIGN KEY (project_id) REFERENCES public.projects(id) NOT VALID;


--
-- TOC entry 4938 (class 2606 OID 148651)
-- Name: jobs fk_project; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.jobs
    ADD CONSTRAINT fk_project FOREIGN KEY (project_id) REFERENCES public.projects(id) ON DELETE CASCADE;


--
-- TOC entry 4918 (class 2606 OID 146020)
-- Name: projects fk_project_category_id; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.projects
    ADD CONSTRAINT fk_project_category_id FOREIGN KEY (project_category_id) REFERENCES public.project_categories(id) NOT VALID;


--
-- TOC entry 4919 (class 2606 OID 146035)
-- Name: projects fk_status_id; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.projects
    ADD CONSTRAINT fk_status_id FOREIGN KEY (status_id) REFERENCES public.status(id) NOT VALID;


--
-- TOC entry 4912 (class 2606 OID 146008)
-- Name: tasks fk_task_id; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.tasks
    ADD CONSTRAINT fk_task_id FOREIGN KEY (task_type_id) REFERENCES public.task_type(id) NOT VALID;


--
-- TOC entry 4947 (class 2606 OID 149057)
-- Name: vendors fk_vendor_address; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.vendors
    ADD CONSTRAINT fk_vendor_address FOREIGN KEY (address_id) REFERENCES public.addresses(id);


--
-- TOC entry 4920 (class 2606 OID 146057)
-- Name: projects fk_work_category_id; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.projects
    ADD CONSTRAINT fk_work_category_id FOREIGN KEY (work_category) REFERENCES public.work_category(id) NOT VALID;


--
-- TOC entry 4928 (class 2606 OID 146102)
-- Name: timers fkf_task_id; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.timers
    ADD CONSTRAINT fkf_task_id FOREIGN KEY (task_id) REFERENCES public.tasks(id) NOT VALID;


--
-- TOC entry 4939 (class 2606 OID 148927)
-- Name: jobs jobs_product_category_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.jobs
    ADD CONSTRAINT jobs_product_category_id_fkey FOREIGN KEY (product_category_id) REFERENCES public.product_category(id);


--
-- TOC entry 5005 (class 2606 OID 649383)
-- Name: media_files media_files_created_by_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.media_files
    ADD CONSTRAINT media_files_created_by_user_id_fkey FOREIGN KEY (created_by_user_id) REFERENCES public.people(employee_id);


--
-- TOC entry 5006 (class 2606 OID 649378)
-- Name: media_files media_files_job_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.media_files
    ADD CONSTRAINT media_files_job_id_fkey FOREIGN KEY (job_id) REFERENCES public.jobs(id) ON DELETE SET NULL;


--
-- TOC entry 5007 (class 2606 OID 649363)
-- Name: media_files media_files_media_category_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.media_files
    ADD CONSTRAINT media_files_media_category_id_fkey FOREIGN KEY (media_category_id) REFERENCES public.media_categories(id);


--
-- TOC entry 5008 (class 2606 OID 649358)
-- Name: media_files media_files_media_type_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.media_files
    ADD CONSTRAINT media_files_media_type_id_fkey FOREIGN KEY (media_type_id) REFERENCES public.media_types(id);


--
-- TOC entry 5009 (class 2606 OID 649388)
-- Name: media_files media_files_modified_by_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.media_files
    ADD CONSTRAINT media_files_modified_by_user_id_fkey FOREIGN KEY (modified_by_user_id) REFERENCES public.people(employee_id);


--
-- TOC entry 5010 (class 2606 OID 649373)
-- Name: media_files media_files_product_category_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.media_files
    ADD CONSTRAINT media_files_product_category_id_fkey FOREIGN KEY (product_category_id) REFERENCES public.product_category(id) ON DELETE SET NULL;


--
-- TOC entry 5011 (class 2606 OID 649368)
-- Name: media_files media_files_project_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.media_files
    ADD CONSTRAINT media_files_project_id_fkey FOREIGN KEY (project_id) REFERENCES public.projects(id) ON DELETE SET NULL;


--
-- TOC entry 4975 (class 2606 OID 580352)
-- Name: next_actions next_actions_contact_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.next_actions
    ADD CONSTRAINT next_actions_contact_id_fkey FOREIGN KEY (contact_id) REFERENCES public.contacts(id) ON DELETE SET NULL;


--
-- TOC entry 4976 (class 2606 OID 580288)
-- Name: next_actions next_actions_created_by_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.next_actions
    ADD CONSTRAINT next_actions_created_by_user_id_fkey FOREIGN KEY (created_by_user_id) REFERENCES public.people(employee_id);


--
-- TOC entry 4977 (class 2606 OID 611907)
-- Name: next_actions next_actions_job_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.next_actions
    ADD CONSTRAINT next_actions_job_id_fkey FOREIGN KEY (job_id) REFERENCES public.jobs(id) ON DELETE SET NULL;


--
-- TOC entry 4978 (class 2606 OID 580293)
-- Name: next_actions next_actions_modified_by_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.next_actions
    ADD CONSTRAINT next_actions_modified_by_user_id_fkey FOREIGN KEY (modified_by_user_id) REFERENCES public.people(employee_id);


--
-- TOC entry 4979 (class 2606 OID 580283)
-- Name: next_actions next_actions_project_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.next_actions
    ADD CONSTRAINT next_actions_project_id_fkey FOREIGN KEY (project_id) REFERENCES public.projects(id) ON DELETE CASCADE;


--
-- TOC entry 5020 (class 2606 OID 696917)
-- Name: option_types option_types_created_by_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.option_types
    ADD CONSTRAINT option_types_created_by_user_id_fkey FOREIGN KEY (created_by_user_id) REFERENCES public.people(employee_id);


--
-- TOC entry 5021 (class 2606 OID 696922)
-- Name: option_types option_types_modified_by_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.option_types
    ADD CONSTRAINT option_types_modified_by_user_id_fkey FOREIGN KEY (modified_by_user_id) REFERENCES public.people(employee_id);


--
-- TOC entry 5022 (class 2606 OID 696945)
-- Name: option_values option_values_created_by_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.option_values
    ADD CONSTRAINT option_values_created_by_user_id_fkey FOREIGN KEY (created_by_user_id) REFERENCES public.people(employee_id);


--
-- TOC entry 5023 (class 2606 OID 696950)
-- Name: option_values option_values_modified_by_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.option_values
    ADD CONSTRAINT option_values_modified_by_user_id_fkey FOREIGN KEY (modified_by_user_id) REFERENCES public.people(employee_id);


--
-- TOC entry 5024 (class 2606 OID 696940)
-- Name: option_values option_values_option_type_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.option_values
    ADD CONSTRAINT option_values_option_type_id_fkey FOREIGN KEY (option_type_id) REFERENCES public.option_types(id) ON DELETE CASCADE;


--
-- TOC entry 4993 (class 2606 OID 580429)
-- Name: product_category_actions product_category_actions_action_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.product_category_actions
    ADD CONSTRAINT product_category_actions_action_id_fkey FOREIGN KEY (action_id) REFERENCES public.actions(id) ON DELETE CASCADE;


--
-- TOC entry 4994 (class 2606 OID 580434)
-- Name: product_category_actions product_category_actions_created_by_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.product_category_actions
    ADD CONSTRAINT product_category_actions_created_by_user_id_fkey FOREIGN KEY (created_by_user_id) REFERENCES public.people(employee_id);


--
-- TOC entry 4995 (class 2606 OID 580439)
-- Name: product_category_actions product_category_actions_modified_by_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.product_category_actions
    ADD CONSTRAINT product_category_actions_modified_by_user_id_fkey FOREIGN KEY (modified_by_user_id) REFERENCES public.people(employee_id);


--
-- TOC entry 4996 (class 2606 OID 580424)
-- Name: product_category_actions product_category_actions_product_category_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.product_category_actions
    ADD CONSTRAINT product_category_actions_product_category_id_fkey FOREIGN KEY (product_category_id) REFERENCES public.product_category(id) ON DELETE CASCADE;


--
-- TOC entry 5025 (class 2606 OID 696976)
-- Name: product_category_option_types product_category_option_types_created_by_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.product_category_option_types
    ADD CONSTRAINT product_category_option_types_created_by_user_id_fkey FOREIGN KEY (created_by_user_id) REFERENCES public.people(employee_id);


--
-- TOC entry 5026 (class 2606 OID 696981)
-- Name: product_category_option_types product_category_option_types_modified_by_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.product_category_option_types
    ADD CONSTRAINT product_category_option_types_modified_by_user_id_fkey FOREIGN KEY (modified_by_user_id) REFERENCES public.people(employee_id);


--
-- TOC entry 5027 (class 2606 OID 696971)
-- Name: product_category_option_types product_category_option_types_option_type_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.product_category_option_types
    ADD CONSTRAINT product_category_option_types_option_type_id_fkey FOREIGN KEY (option_type_id) REFERENCES public.option_types(id) ON DELETE CASCADE;


--
-- TOC entry 5028 (class 2606 OID 696966)
-- Name: product_category_option_types product_category_option_types_product_category_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.product_category_option_types
    ADD CONSTRAINT product_category_option_types_product_category_id_fkey FOREIGN KEY (product_category_id) REFERENCES public.product_category(id) ON DELETE CASCADE;


--
-- TOC entry 4945 (class 2606 OID 148902)
-- Name: product_category_supplies product_category_supplies_product_category_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.product_category_supplies
    ADD CONSTRAINT product_category_supplies_product_category_id_fkey FOREIGN KEY (product_category_id) REFERENCES public.product_category(id) ON DELETE CASCADE;


--
-- TOC entry 4946 (class 2606 OID 148907)
-- Name: product_category_supplies product_category_supplies_supply_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.product_category_supplies
    ADD CONSTRAINT product_category_supplies_supply_id_fkey FOREIGN KEY (supply_id) REFERENCES public.supplies(id);


--
-- TOC entry 5012 (class 2606 OID 649757)
-- Name: production_capacity_weekly production_capacity_weekly_employee_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.production_capacity_weekly
    ADD CONSTRAINT production_capacity_weekly_employee_id_fkey FOREIGN KEY (employee_id) REFERENCES public.people(employee_id);


--
-- TOC entry 4936 (class 2606 OID 147818)
-- Name: project_assignments project_assignments_project_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.project_assignments
    ADD CONSTRAINT project_assignments_project_id_fkey FOREIGN KEY (project_id) REFERENCES public.projects(id) ON DELETE CASCADE;


--
-- TOC entry 4937 (class 2606 OID 147794)
-- Name: project_assignments project_assignments_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.project_assignments
    ADD CONSTRAINT project_assignments_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.people(employee_id) ON DELETE CASCADE;


--
-- TOC entry 4997 (class 2606 OID 580519)
-- Name: project_contacts project_contacts_contact_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.project_contacts
    ADD CONSTRAINT project_contacts_contact_id_fkey FOREIGN KEY (contact_id) REFERENCES public.contacts(id) ON DELETE CASCADE;


--
-- TOC entry 4998 (class 2606 OID 580524)
-- Name: project_contacts project_contacts_contact_type_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.project_contacts
    ADD CONSTRAINT project_contacts_contact_type_id_fkey FOREIGN KEY (contact_type_id) REFERENCES public.contact_type(id);


--
-- TOC entry 4999 (class 2606 OID 580514)
-- Name: project_contacts project_contacts_project_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.project_contacts
    ADD CONSTRAINT project_contacts_project_id_fkey FOREIGN KEY (project_id) REFERENCES public.projects(id) ON DELETE CASCADE;


--
-- TOC entry 4952 (class 2606 OID 149003)
-- Name: purchase_orders purchase_orders_vendor_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.purchase_orders
    ADD CONSTRAINT purchase_orders_vendor_id_fkey FOREIGN KEY (vendor_id) REFERENCES public.vendors(id);


--
-- TOC entry 4921 (class 2606 OID 152091)
-- Name: status status_created_by_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.status
    ADD CONSTRAINT status_created_by_user_id_fkey FOREIGN KEY (created_by_user_id) REFERENCES public.people(employee_id);


--
-- TOC entry 4922 (class 2606 OID 152096)
-- Name: status status_modified_by_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.status
    ADD CONSTRAINT status_modified_by_user_id_fkey FOREIGN KEY (modified_by_user_id) REFERENCES public.people(employee_id);


--
-- TOC entry 4940 (class 2606 OID 152103)
-- Name: supplies supplies_created_by_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.supplies
    ADD CONSTRAINT supplies_created_by_user_id_fkey FOREIGN KEY (created_by_user_id) REFERENCES public.people(employee_id);


--
-- TOC entry 4941 (class 2606 OID 148944)
-- Name: supplies supplies_creator_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.supplies
    ADD CONSTRAINT supplies_creator_id_fkey FOREIGN KEY (creator_id) REFERENCES public.people(employee_id) ON DELETE RESTRICT;


--
-- TOC entry 4942 (class 2606 OID 152108)
-- Name: supplies supplies_modified_by_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.supplies
    ADD CONSTRAINT supplies_modified_by_user_id_fkey FOREIGN KEY (modified_by_user_id) REFERENCES public.people(employee_id);


--
-- TOC entry 4954 (class 2606 OID 152115)
-- Name: tags tags_created_by_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.tags
    ADD CONSTRAINT tags_created_by_user_id_fkey FOREIGN KEY (created_by_user_id) REFERENCES public.people(employee_id);


--
-- TOC entry 4955 (class 2606 OID 152120)
-- Name: tags tags_modified_by_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.tags
    ADD CONSTRAINT tags_modified_by_user_id_fkey FOREIGN KEY (modified_by_user_id) REFERENCES public.people(employee_id);


--
-- TOC entry 4924 (class 2606 OID 152126)
-- Name: task_assignments task_assignments_created_by_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.task_assignments
    ADD CONSTRAINT task_assignments_created_by_user_id_fkey FOREIGN KEY (created_by_user_id) REFERENCES public.people(employee_id);


--
-- TOC entry 4925 (class 2606 OID 146072)
-- Name: task_assignments task_assignments_employee_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.task_assignments
    ADD CONSTRAINT task_assignments_employee_id_fkey FOREIGN KEY (employee_id) REFERENCES public.people(employee_id) ON DELETE CASCADE;


--
-- TOC entry 4926 (class 2606 OID 152131)
-- Name: task_assignments task_assignments_modified_by_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.task_assignments
    ADD CONSTRAINT task_assignments_modified_by_user_id_fkey FOREIGN KEY (modified_by_user_id) REFERENCES public.people(employee_id);


--
-- TOC entry 4927 (class 2606 OID 146067)
-- Name: task_assignments task_assignments_task_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.task_assignments
    ADD CONSTRAINT task_assignments_task_id_fkey FOREIGN KEY (task_id) REFERENCES public.tasks(id) ON DELETE CASCADE;


--
-- TOC entry 5013 (class 2606 OID 657039)
-- Name: task_overruns task_forecasts_task_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.task_overruns
    ADD CONSTRAINT task_forecasts_task_id_fkey FOREIGN KEY (task_id) REFERENCES public.tasks(id) ON DELETE CASCADE;


--
-- TOC entry 4907 (class 2606 OID 16451)
-- Name: Timelog task_id_fk; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public."Timelog"
    ADD CONSTRAINT task_id_fk FOREIGN KEY ("Task ID") REFERENCES public.task_list_raw("Task ID") NOT VALID;


--
-- TOC entry 4956 (class 2606 OID 152138)
-- Name: task_tags task_tags_created_by_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.task_tags
    ADD CONSTRAINT task_tags_created_by_user_id_fkey FOREIGN KEY (created_by_user_id) REFERENCES public.people(employee_id);


--
-- TOC entry 4957 (class 2606 OID 152143)
-- Name: task_tags task_tags_modified_by_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.task_tags
    ADD CONSTRAINT task_tags_modified_by_user_id_fkey FOREIGN KEY (modified_by_user_id) REFERENCES public.people(employee_id);


--
-- TOC entry 4958 (class 2606 OID 152049)
-- Name: task_tags task_tags_tag_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.task_tags
    ADD CONSTRAINT task_tags_tag_id_fkey FOREIGN KEY (tag_id) REFERENCES public.tags(id) ON DELETE CASCADE;


--
-- TOC entry 4959 (class 2606 OID 152044)
-- Name: task_tags task_tags_task_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.task_tags
    ADD CONSTRAINT task_tags_task_id_fkey FOREIGN KEY (task_id) REFERENCES public.tasks(id) ON DELETE CASCADE;


--
-- TOC entry 4971 (class 2606 OID 167364)
-- Name: task_time_allocation task_time_allocation_created_by_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.task_time_allocation
    ADD CONSTRAINT task_time_allocation_created_by_user_id_fkey FOREIGN KEY (created_by_user_id) REFERENCES public.people(employee_id);


--
-- TOC entry 4972 (class 2606 OID 167359)
-- Name: task_time_allocation task_time_allocation_employee_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.task_time_allocation
    ADD CONSTRAINT task_time_allocation_employee_id_fkey FOREIGN KEY (employee_id) REFERENCES public.people(employee_id) ON DELETE CASCADE;


--
-- TOC entry 4973 (class 2606 OID 167369)
-- Name: task_time_allocation task_time_allocation_modified_by_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.task_time_allocation
    ADD CONSTRAINT task_time_allocation_modified_by_user_id_fkey FOREIGN KEY (modified_by_user_id) REFERENCES public.people(employee_id);


--
-- TOC entry 4974 (class 2606 OID 167354)
-- Name: task_time_allocation task_time_allocation_task_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.task_time_allocation
    ADD CONSTRAINT task_time_allocation_task_id_fkey FOREIGN KEY (task_id) REFERENCES public.tasks(id) ON DELETE CASCADE;


--
-- TOC entry 5014 (class 2606 OID 657099)
-- Name: task_week_plan task_week_plan_task_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.task_week_plan
    ADD CONSTRAINT task_week_plan_task_id_fkey FOREIGN KEY (task_id) REFERENCES public.tasks(id) ON DELETE CASCADE;


--
-- TOC entry 4913 (class 2606 OID 152149)
-- Name: tasks tasks_created_by_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.tasks
    ADD CONSTRAINT tasks_created_by_user_id_fkey FOREIGN KEY (created_by_user_id) REFERENCES public.people(employee_id);


--
-- TOC entry 4914 (class 2606 OID 152154)
-- Name: tasks tasks_modified_by_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.tasks
    ADD CONSTRAINT tasks_modified_by_user_id_fkey FOREIGN KEY (modified_by_user_id) REFERENCES public.people(employee_id);


--
-- TOC entry 4932 (class 2606 OID 152160)
-- Name: time_logs time_logs_created_by_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.time_logs
    ADD CONSTRAINT time_logs_created_by_user_id_fkey FOREIGN KEY (created_by_user_id) REFERENCES public.people(employee_id);


--
-- TOC entry 4933 (class 2606 OID 146801)
-- Name: time_logs time_logs_email_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.time_logs
    ADD CONSTRAINT time_logs_email_fkey FOREIGN KEY (email) REFERENCES public.people(email);


--
-- TOC entry 4934 (class 2606 OID 152165)
-- Name: time_logs time_logs_modified_by_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.time_logs
    ADD CONSTRAINT time_logs_modified_by_user_id_fkey FOREIGN KEY (modified_by_user_id) REFERENCES public.people(employee_id);


--
-- TOC entry 4935 (class 2606 OID 146806)
-- Name: time_logs time_logs_task_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.time_logs
    ADD CONSTRAINT time_logs_task_id_fkey FOREIGN KEY (task_id) REFERENCES public.tasks(id);


--
-- TOC entry 4930 (class 2606 OID 146784)
-- Name: user_timers user_timers_email_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.user_timers
    ADD CONSTRAINT user_timers_email_fkey FOREIGN KEY (email) REFERENCES public.people(email);


--
-- TOC entry 4931 (class 2606 OID 146789)
-- Name: user_timers user_timers_task_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.user_timers
    ADD CONSTRAINT user_timers_task_id_fkey FOREIGN KEY (task_id) REFERENCES public.tasks(id);


--
-- TOC entry 4948 (class 2606 OID 152171)
-- Name: vendor_supplies vendor_supplies_created_by_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.vendor_supplies
    ADD CONSTRAINT vendor_supplies_created_by_user_id_fkey FOREIGN KEY (created_by_user_id) REFERENCES public.people(employee_id);


--
-- TOC entry 4949 (class 2606 OID 152176)
-- Name: vendor_supplies vendor_supplies_modified_by_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.vendor_supplies
    ADD CONSTRAINT vendor_supplies_modified_by_user_id_fkey FOREIGN KEY (modified_by_user_id) REFERENCES public.people(employee_id);


--
-- TOC entry 4950 (class 2606 OID 148985)
-- Name: vendor_supplies vendor_supplies_supply_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.vendor_supplies
    ADD CONSTRAINT vendor_supplies_supply_id_fkey FOREIGN KEY (supply_id) REFERENCES public.supplies(id);


--
-- TOC entry 4951 (class 2606 OID 148980)
-- Name: vendor_supplies vendor_supplies_vendor_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.vendor_supplies
    ADD CONSTRAINT vendor_supplies_vendor_id_fkey FOREIGN KEY (vendor_id) REFERENCES public.vendors(id);


--
-- TOC entry 4986 (class 2606 OID 580374)
-- Name: waiting_for waiting_for_contact_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.waiting_for
    ADD CONSTRAINT waiting_for_contact_id_fkey FOREIGN KEY (contact_id) REFERENCES public.contacts(id) ON DELETE SET NULL;


--
-- TOC entry 4987 (class 2606 OID 580379)
-- Name: waiting_for waiting_for_created_by_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.waiting_for
    ADD CONSTRAINT waiting_for_created_by_user_id_fkey FOREIGN KEY (created_by_user_id) REFERENCES public.people(employee_id);


--
-- TOC entry 4988 (class 2606 OID 611902)
-- Name: waiting_for waiting_for_job_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.waiting_for
    ADD CONSTRAINT waiting_for_job_id_fkey FOREIGN KEY (job_id) REFERENCES public.jobs(id) ON DELETE SET NULL;


--
-- TOC entry 4989 (class 2606 OID 580384)
-- Name: waiting_for waiting_for_modified_by_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.waiting_for
    ADD CONSTRAINT waiting_for_modified_by_user_id_fkey FOREIGN KEY (modified_by_user_id) REFERENCES public.people(employee_id);


--
-- TOC entry 4990 (class 2606 OID 580369)
-- Name: waiting_for waiting_for_project_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: clickup
--

ALTER TABLE ONLY public.waiting_for
    ADD CONSTRAINT waiting_for_project_id_fkey FOREIGN KEY (project_id) REFERENCES public.projects(id) ON DELETE CASCADE;


--
-- TOC entry 5192 (class 0 OID 0)
-- Dependencies: 5
-- Name: SCHEMA public; Type: ACL; Schema: -; Owner: cloudsqlsuperuser
--

REVOKE USAGE ON SCHEMA public FROM PUBLIC;
GRANT ALL ON SCHEMA public TO PUBLIC;
GRANT USAGE ON SCHEMA public TO ai_readonly;
GRANT USAGE ON SCHEMA public TO readonly_user;
GRANT USAGE ON SCHEMA public TO rag_ingest_user;


--
-- TOC entry 5194 (class 0 OID 0)
-- Dependencies: 444
-- Name: FUNCTION pg_replication_origin_advance(text, pg_lsn); Type: ACL; Schema: pg_catalog; Owner: cloudsqladmin
--

GRANT ALL ON FUNCTION pg_catalog.pg_replication_origin_advance(text, pg_lsn) TO cloudsqlsuperuser;


--
-- TOC entry 5195 (class 0 OID 0)
-- Dependencies: 446
-- Name: FUNCTION pg_replication_origin_create(text); Type: ACL; Schema: pg_catalog; Owner: cloudsqladmin
--

GRANT ALL ON FUNCTION pg_catalog.pg_replication_origin_create(text) TO cloudsqlsuperuser;


--
-- TOC entry 5196 (class 0 OID 0)
-- Dependencies: 443
-- Name: FUNCTION pg_replication_origin_drop(text); Type: ACL; Schema: pg_catalog; Owner: cloudsqladmin
--

GRANT ALL ON FUNCTION pg_catalog.pg_replication_origin_drop(text) TO cloudsqlsuperuser;


--
-- TOC entry 5197 (class 0 OID 0)
-- Dependencies: 447
-- Name: FUNCTION pg_replication_origin_oid(text); Type: ACL; Schema: pg_catalog; Owner: cloudsqladmin
--

GRANT ALL ON FUNCTION pg_catalog.pg_replication_origin_oid(text) TO cloudsqlsuperuser;


--
-- TOC entry 5198 (class 0 OID 0)
-- Dependencies: 445
-- Name: FUNCTION pg_replication_origin_progress(text, boolean); Type: ACL; Schema: pg_catalog; Owner: cloudsqladmin
--

GRANT ALL ON FUNCTION pg_catalog.pg_replication_origin_progress(text, boolean) TO cloudsqlsuperuser;


--
-- TOC entry 5199 (class 0 OID 0)
-- Dependencies: 410
-- Name: FUNCTION pg_replication_origin_session_is_setup(); Type: ACL; Schema: pg_catalog; Owner: cloudsqladmin
--

GRANT ALL ON FUNCTION pg_catalog.pg_replication_origin_session_is_setup() TO cloudsqlsuperuser;


--
-- TOC entry 5200 (class 0 OID 0)
-- Dependencies: 411
-- Name: FUNCTION pg_replication_origin_session_progress(boolean); Type: ACL; Schema: pg_catalog; Owner: cloudsqladmin
--

GRANT ALL ON FUNCTION pg_catalog.pg_replication_origin_session_progress(boolean) TO cloudsqlsuperuser;


--
-- TOC entry 5201 (class 0 OID 0)
-- Dependencies: 412
-- Name: FUNCTION pg_replication_origin_session_reset(); Type: ACL; Schema: pg_catalog; Owner: cloudsqladmin
--

GRANT ALL ON FUNCTION pg_catalog.pg_replication_origin_session_reset() TO cloudsqlsuperuser;


--
-- TOC entry 5202 (class 0 OID 0)
-- Dependencies: 413
-- Name: FUNCTION pg_replication_origin_session_setup(text); Type: ACL; Schema: pg_catalog; Owner: cloudsqladmin
--

GRANT ALL ON FUNCTION pg_catalog.pg_replication_origin_session_setup(text) TO cloudsqlsuperuser;


--
-- TOC entry 5203 (class 0 OID 0)
-- Dependencies: 414
-- Name: FUNCTION pg_replication_origin_xact_reset(); Type: ACL; Schema: pg_catalog; Owner: cloudsqladmin
--

GRANT ALL ON FUNCTION pg_catalog.pg_replication_origin_xact_reset() TO cloudsqlsuperuser;


--
-- TOC entry 5204 (class 0 OID 0)
-- Dependencies: 415
-- Name: FUNCTION pg_replication_origin_xact_setup(pg_lsn, timestamp with time zone); Type: ACL; Schema: pg_catalog; Owner: cloudsqladmin
--

GRANT ALL ON FUNCTION pg_catalog.pg_replication_origin_xact_setup(pg_lsn, timestamp with time zone) TO cloudsqlsuperuser;


--
-- TOC entry 5205 (class 0 OID 0)
-- Dependencies: 416
-- Name: FUNCTION pg_show_replication_origin_status(OUT local_id oid, OUT external_id text, OUT remote_lsn pg_lsn, OUT local_lsn pg_lsn); Type: ACL; Schema: pg_catalog; Owner: cloudsqladmin
--

GRANT ALL ON FUNCTION pg_catalog.pg_show_replication_origin_status(OUT local_id oid, OUT external_id text, OUT remote_lsn pg_lsn, OUT local_lsn pg_lsn) TO cloudsqlsuperuser;


--
-- TOC entry 5206 (class 0 OID 0)
-- Dependencies: 271
-- Name: TABLE "Timelog"; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON TABLE public."Timelog" TO ai_readonly;
GRANT SELECT ON TABLE public."Timelog" TO readonly_user;


--
-- TOC entry 5208 (class 0 OID 0)
-- Dependencies: 274
-- Name: SEQUENCE "Timelog_id_seq"; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON SEQUENCE public."Timelog_id_seq" TO readonly_user;


--
-- TOC entry 5210 (class 0 OID 0)
-- Dependencies: 360
-- Name: TABLE actions; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON TABLE public.actions TO ai_readonly;
GRANT SELECT ON TABLE public.actions TO readonly_user;


--
-- TOC entry 5211 (class 0 OID 0)
-- Dependencies: 359
-- Name: SEQUENCE actions_id_seq; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON SEQUENCE public.actions_id_seq TO readonly_user;


--
-- TOC entry 5212 (class 0 OID 0)
-- Dependencies: 276
-- Name: TABLE addresses; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON TABLE public.addresses TO ai_readonly;
GRANT SELECT ON TABLE public.addresses TO readonly_user;


--
-- TOC entry 5214 (class 0 OID 0)
-- Dependencies: 277
-- Name: SEQUENCE address_id_seq; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON SEQUENCE public.address_id_seq TO readonly_user;


--
-- TOC entry 5215 (class 0 OID 0)
-- Dependencies: 369
-- Name: TABLE app_versions; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON TABLE public.app_versions TO ai_readonly;
GRANT SELECT ON TABLE public.app_versions TO readonly_user;


--
-- TOC entry 5217 (class 0 OID 0)
-- Dependencies: 368
-- Name: SEQUENCE app_versions_id_seq; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON SEQUENCE public.app_versions_id_seq TO readonly_user;


--
-- TOC entry 5218 (class 0 OID 0)
-- Dependencies: 339
-- Name: TABLE audit_logs; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON TABLE public.audit_logs TO ai_readonly;
GRANT SELECT ON TABLE public.audit_logs TO readonly_user;


--
-- TOC entry 5219 (class 0 OID 0)
-- Dependencies: 341
-- Name: TABLE audit_logs_backup; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON TABLE public.audit_logs_backup TO ai_readonly;
GRANT SELECT ON TABLE public.audit_logs_backup TO readonly_user;


--
-- TOC entry 5221 (class 0 OID 0)
-- Dependencies: 338
-- Name: SEQUENCE audit_logs_log_id_seq; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON SEQUENCE public.audit_logs_log_id_seq TO readonly_user;


--
-- TOC entry 5222 (class 0 OID 0)
-- Dependencies: 323
-- Name: TABLE bid_materials; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON TABLE public.bid_materials TO ai_readonly;
GRANT SELECT ON TABLE public.bid_materials TO readonly_user;


--
-- TOC entry 5224 (class 0 OID 0)
-- Dependencies: 322
-- Name: SEQUENCE bid_materials_id_seq; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON SEQUENCE public.bid_materials_id_seq TO readonly_user;


--
-- TOC entry 5227 (class 0 OID 0)
-- Dependencies: 333
-- Name: TABLE bid_time_estimates; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON TABLE public.bid_time_estimates TO ai_readonly;
GRANT SELECT ON TABLE public.bid_time_estimates TO readonly_user;


--
-- TOC entry 5229 (class 0 OID 0)
-- Dependencies: 332
-- Name: SEQUENCE bid_time_estimates_id_seq; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON SEQUENCE public.bid_time_estimates_id_seq TO readonly_user;


--
-- TOC entry 5233 (class 0 OID 0)
-- Dependencies: 343
-- Name: TABLE break_even_rates; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON TABLE public.break_even_rates TO ai_readonly;
GRANT SELECT ON TABLE public.break_even_rates TO readonly_user;


--
-- TOC entry 5234 (class 0 OID 0)
-- Dependencies: 342
-- Name: SEQUENCE break_even_rates_id_seq; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON SEQUENCE public.break_even_rates_id_seq TO readonly_user;


--
-- TOC entry 5235 (class 0 OID 0)
-- Dependencies: 365
-- Name: TABLE call_events; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON TABLE public.call_events TO ai_readonly;
GRANT SELECT ON TABLE public.call_events TO readonly_user;


--
-- TOC entry 5236 (class 0 OID 0)
-- Dependencies: 304
-- Name: TABLE color; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON TABLE public.color TO ai_readonly;
GRANT SELECT ON TABLE public.color TO readonly_user;


--
-- TOC entry 5238 (class 0 OID 0)
-- Dependencies: 303
-- Name: SEQUENCE color_id_seq; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON SEQUENCE public.color_id_seq TO readonly_user;


--
-- TOC entry 5240 (class 0 OID 0)
-- Dependencies: 354
-- Name: TABLE contact_type; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON TABLE public.contact_type TO ai_readonly;
GRANT SELECT ON TABLE public.contact_type TO readonly_user;


--
-- TOC entry 5241 (class 0 OID 0)
-- Dependencies: 353
-- Name: SEQUENCE contact_type_id_seq; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON SEQUENCE public.contact_type_id_seq TO readonly_user;


--
-- TOC entry 5243 (class 0 OID 0)
-- Dependencies: 356
-- Name: TABLE contacts; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON TABLE public.contacts TO ai_readonly;
GRANT SELECT ON TABLE public.contacts TO readonly_user;


--
-- TOC entry 5244 (class 0 OID 0)
-- Dependencies: 355
-- Name: SEQUENCE contacts_id_seq; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON SEQUENCE public.contacts_id_seq TO readonly_user;


--
-- TOC entry 5245 (class 0 OID 0)
-- Dependencies: 340
-- Name: TABLE current_user_context; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON TABLE public.current_user_context TO ai_readonly;
GRANT SELECT ON TABLE public.current_user_context TO readonly_user;


--
-- TOC entry 5246 (class 0 OID 0)
-- Dependencies: 284
-- Name: TABLE customer_type; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON TABLE public.customer_type TO ai_readonly;
GRANT SELECT ON TABLE public.customer_type TO readonly_user;


--
-- TOC entry 5247 (class 0 OID 0)
-- Dependencies: 398
-- Name: TABLE description_templates; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON TABLE public.description_templates TO ai_readonly;
GRANT SELECT ON TABLE public.description_templates TO readonly_user;


--
-- TOC entry 5248 (class 0 OID 0)
-- Dependencies: 397
-- Name: SEQUENCE description_templates_id_seq; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON SEQUENCE public.description_templates_id_seq TO readonly_user;


--
-- TOC entry 5249 (class 0 OID 0)
-- Dependencies: 396
-- Name: TABLE doc_chunks; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON TABLE public.doc_chunks TO ai_readonly;
GRANT SELECT,REFERENCES,TRIGGER,TRUNCATE ON TABLE public.doc_chunks TO readonly_user;
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE public.doc_chunks TO rag_ingest_user;


--
-- TOC entry 5251 (class 0 OID 0)
-- Dependencies: 395
-- Name: SEQUENCE doc_chunks_id_seq; Type: ACL; Schema: public; Owner: clickup
--

GRANT UPDATE ON SEQUENCE public.doc_chunks_id_seq TO readonly_user;
GRANT SELECT,USAGE ON SEQUENCE public.doc_chunks_id_seq TO rag_ingest_user;


--
-- TOC entry 5252 (class 0 OID 0)
-- Dependencies: 310
-- Name: TABLE email_archive; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON TABLE public.email_archive TO ai_readonly;
GRANT SELECT ON TABLE public.email_archive TO readonly_user;


--
-- TOC entry 5254 (class 0 OID 0)
-- Dependencies: 367
-- Name: SEQUENCE email_archive_id_seq; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON SEQUENCE public.email_archive_id_seq TO readonly_user;


--
-- TOC entry 5255 (class 0 OID 0)
-- Dependencies: 371
-- Name: TABLE email_exclusion_rules; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON TABLE public.email_exclusion_rules TO ai_readonly;
GRANT SELECT ON TABLE public.email_exclusion_rules TO readonly_user;


--
-- TOC entry 5257 (class 0 OID 0)
-- Dependencies: 370
-- Name: SEQUENCE email_exclusion_rules_id_seq; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON SEQUENCE public.email_exclusion_rules_id_seq TO readonly_user;


--
-- TOC entry 5258 (class 0 OID 0)
-- Dependencies: 408
-- Name: TABLE email_media_links; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON TABLE public.email_media_links TO ai_readonly;
GRANT SELECT ON TABLE public.email_media_links TO readonly_user;


--
-- TOC entry 5260 (class 0 OID 0)
-- Dependencies: 407
-- Name: SEQUENCE email_media_links_id_seq; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON SEQUENCE public.email_media_links_id_seq TO readonly_user;


--
-- TOC entry 5261 (class 0 OID 0)
-- Dependencies: 373
-- Name: TABLE email_review_queue; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON TABLE public.email_review_queue TO ai_readonly;
GRANT SELECT ON TABLE public.email_review_queue TO readonly_user;


--
-- TOC entry 5263 (class 0 OID 0)
-- Dependencies: 372
-- Name: SEQUENCE email_review_queue_id_seq; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON SEQUENCE public.email_review_queue_id_seq TO readonly_user;


--
-- TOC entry 5264 (class 0 OID 0)
-- Dependencies: 406
-- Name: TABLE estimate_job_options; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON TABLE public.estimate_job_options TO ai_readonly;
GRANT SELECT ON TABLE public.estimate_job_options TO readonly_user;


--
-- TOC entry 5265 (class 0 OID 0)
-- Dependencies: 405
-- Name: SEQUENCE estimate_job_options_id_seq; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON SEQUENCE public.estimate_job_options_id_seq TO readonly_user;


--
-- TOC entry 5266 (class 0 OID 0)
-- Dependencies: 348
-- Name: TABLE estimate_jobs; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON TABLE public.estimate_jobs TO ai_readonly;
GRANT SELECT ON TABLE public.estimate_jobs TO readonly_user;


--
-- TOC entry 5268 (class 0 OID 0)
-- Dependencies: 347
-- Name: SEQUENCE estimate_jobs_id_seq; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON SEQUENCE public.estimate_jobs_id_seq TO readonly_user;


--
-- TOC entry 5270 (class 0 OID 0)
-- Dependencies: 346
-- Name: TABLE estimates; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON TABLE public.estimates TO ai_readonly;
GRANT SELECT ON TABLE public.estimates TO readonly_user;


--
-- TOC entry 5272 (class 0 OID 0)
-- Dependencies: 345
-- Name: SEQUENCE estimates_id_seq; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON SEQUENCE public.estimates_id_seq TO readonly_user;


--
-- TOC entry 5273 (class 0 OID 0)
-- Dependencies: 394
-- Name: TABLE fire_pit_variant_categories; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON TABLE public.fire_pit_variant_categories TO ai_readonly;
GRANT SELECT ON TABLE public.fire_pit_variant_categories TO readonly_user;


--
-- TOC entry 5275 (class 0 OID 0)
-- Dependencies: 393
-- Name: SEQUENCE fire_pit_variant_categories_id_seq; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON SEQUENCE public.fire_pit_variant_categories_id_seq TO readonly_user;


--
-- TOC entry 5276 (class 0 OID 0)
-- Dependencies: 392
-- Name: TABLE fire_pit_variants; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON TABLE public.fire_pit_variants TO ai_readonly;
GRANT SELECT ON TABLE public.fire_pit_variants TO readonly_user;


--
-- TOC entry 5278 (class 0 OID 0)
-- Dependencies: 391
-- Name: SEQUENCE fire_pit_variants_id_seq; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON SEQUENCE public.fire_pit_variants_id_seq TO readonly_user;


--
-- TOC entry 5279 (class 0 OID 0)
-- Dependencies: 386
-- Name: TABLE forecast_periods; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON TABLE public.forecast_periods TO ai_readonly;
GRANT SELECT ON TABLE public.forecast_periods TO readonly_user;


--
-- TOC entry 5281 (class 0 OID 0)
-- Dependencies: 385
-- Name: SEQUENCE forecast_periods_id_seq; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON SEQUENCE public.forecast_periods_id_seq TO readonly_user;


--
-- TOC entry 5282 (class 0 OID 0)
-- Dependencies: 290
-- Name: TABLE internal_people; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON TABLE public.internal_people TO ai_readonly;
GRANT SELECT ON TABLE public.internal_people TO readonly_user;


--
-- TOC entry 5286 (class 0 OID 0)
-- Dependencies: 319
-- Name: TABLE jobs; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON TABLE public.jobs TO ai_readonly;
GRANT SELECT ON TABLE public.jobs TO readonly_user;


--
-- TOC entry 5288 (class 0 OID 0)
-- Dependencies: 318
-- Name: SEQUENCE jobs_id_seq; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON SEQUENCE public.jobs_id_seq TO readonly_user;


--
-- TOC entry 5289 (class 0 OID 0)
-- Dependencies: 377
-- Name: TABLE media_categories; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON TABLE public.media_categories TO ai_readonly;
GRANT SELECT ON TABLE public.media_categories TO readonly_user;


--
-- TOC entry 5291 (class 0 OID 0)
-- Dependencies: 376
-- Name: SEQUENCE media_categories_id_seq; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON SEQUENCE public.media_categories_id_seq TO readonly_user;


--
-- TOC entry 5292 (class 0 OID 0)
-- Dependencies: 379
-- Name: TABLE media_files; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON TABLE public.media_files TO ai_readonly;
GRANT SELECT ON TABLE public.media_files TO readonly_user;


--
-- TOC entry 5294 (class 0 OID 0)
-- Dependencies: 378
-- Name: SEQUENCE media_files_id_seq; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON SEQUENCE public.media_files_id_seq TO readonly_user;


--
-- TOC entry 5295 (class 0 OID 0)
-- Dependencies: 375
-- Name: TABLE media_types; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON TABLE public.media_types TO ai_readonly;
GRANT SELECT ON TABLE public.media_types TO readonly_user;


--
-- TOC entry 5296 (class 0 OID 0)
-- Dependencies: 289
-- Name: TABLE people; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON TABLE public.people TO ai_readonly;
GRANT SELECT ON TABLE public.people TO readonly_user;


--
-- TOC entry 5297 (class 0 OID 0)
-- Dependencies: 297
-- Name: TABLE product_category; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON TABLE public.product_category TO ai_readonly;
GRANT SELECT ON TABLE public.product_category TO readonly_user;


--
-- TOC entry 5298 (class 0 OID 0)
-- Dependencies: 283
-- Name: TABLE projects; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON TABLE public.projects TO ai_readonly;
GRANT SELECT ON TABLE public.projects TO readonly_user;


--
-- TOC entry 5299 (class 0 OID 0)
-- Dependencies: 380
-- Name: TABLE media_files_with_details; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON TABLE public.media_files_with_details TO ai_readonly;
GRANT SELECT ON TABLE public.media_files_with_details TO readonly_user;


--
-- TOC entry 5301 (class 0 OID 0)
-- Dependencies: 374
-- Name: SEQUENCE media_types_id_seq; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON SEQUENCE public.media_types_id_seq TO readonly_user;


--
-- TOC entry 5305 (class 0 OID 0)
-- Dependencies: 352
-- Name: TABLE next_actions; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON TABLE public.next_actions TO ai_readonly;
GRANT SELECT ON TABLE public.next_actions TO readonly_user;


--
-- TOC entry 5306 (class 0 OID 0)
-- Dependencies: 351
-- Name: SEQUENCE next_actions_id_seq; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON SEQUENCE public.next_actions_id_seq TO readonly_user;


--
-- TOC entry 5307 (class 0 OID 0)
-- Dependencies: 400
-- Name: TABLE option_types; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON TABLE public.option_types TO ai_readonly;
GRANT SELECT ON TABLE public.option_types TO readonly_user;


--
-- TOC entry 5308 (class 0 OID 0)
-- Dependencies: 399
-- Name: SEQUENCE option_types_id_seq; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON SEQUENCE public.option_types_id_seq TO readonly_user;


--
-- TOC entry 5309 (class 0 OID 0)
-- Dependencies: 402
-- Name: TABLE option_values; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON TABLE public.option_values TO ai_readonly;
GRANT SELECT ON TABLE public.option_values TO readonly_user;


--
-- TOC entry 5310 (class 0 OID 0)
-- Dependencies: 401
-- Name: SEQUENCE option_values_id_seq; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON SEQUENCE public.option_values_id_seq TO readonly_user;


--
-- TOC entry 5311 (class 0 OID 0)
-- Dependencies: 286
-- Name: TABLE payment_status; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON TABLE public.payment_status TO ai_readonly;
GRANT SELECT ON TABLE public.payment_status TO readonly_user;


--
-- TOC entry 5313 (class 0 OID 0)
-- Dependencies: 285
-- Name: SEQUENCE payment_status_id_seq; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON SEQUENCE public.payment_status_id_seq TO readonly_user;


--
-- TOC entry 5315 (class 0 OID 0)
-- Dependencies: 288
-- Name: SEQUENCE people_employee_id_seq; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON SEQUENCE public.people_employee_id_seq TO readonly_user;


--
-- TOC entry 5316 (class 0 OID 0)
-- Dependencies: 307
-- Name: TABLE priority; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON TABLE public.priority TO ai_readonly;
GRANT SELECT ON TABLE public.priority TO readonly_user;


--
-- TOC entry 5318 (class 0 OID 0)
-- Dependencies: 306
-- Name: SEQUENCE priority_id_seq; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON SEQUENCE public.priority_id_seq TO readonly_user;


--
-- TOC entry 5320 (class 0 OID 0)
-- Dependencies: 362
-- Name: TABLE product_category_actions; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON TABLE public.product_category_actions TO ai_readonly;
GRANT SELECT ON TABLE public.product_category_actions TO readonly_user;


--
-- TOC entry 5321 (class 0 OID 0)
-- Dependencies: 361
-- Name: SEQUENCE product_category_actions_id_seq; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON SEQUENCE public.product_category_actions_id_seq TO readonly_user;


--
-- TOC entry 5323 (class 0 OID 0)
-- Dependencies: 296
-- Name: SEQUENCE product_category_id_seq; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON SEQUENCE public.product_category_id_seq TO readonly_user;


--
-- TOC entry 5324 (class 0 OID 0)
-- Dependencies: 404
-- Name: TABLE product_category_option_types; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON TABLE public.product_category_option_types TO ai_readonly;
GRANT SELECT ON TABLE public.product_category_option_types TO readonly_user;


--
-- TOC entry 5325 (class 0 OID 0)
-- Dependencies: 403
-- Name: SEQUENCE product_category_option_types_id_seq; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON SEQUENCE public.product_category_option_types_id_seq TO readonly_user;


--
-- TOC entry 5326 (class 0 OID 0)
-- Dependencies: 325
-- Name: TABLE product_category_supplies; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON TABLE public.product_category_supplies TO ai_readonly;
GRANT SELECT ON TABLE public.product_category_supplies TO readonly_user;


--
-- TOC entry 5328 (class 0 OID 0)
-- Dependencies: 324
-- Name: SEQUENCE product_category_supplies_id_seq; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON SEQUENCE public.product_category_supplies_id_seq TO readonly_user;


--
-- TOC entry 5329 (class 0 OID 0)
-- Dependencies: 383
-- Name: TABLE production_capacity_weekly; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON TABLE public.production_capacity_weekly TO ai_readonly;
GRANT SELECT ON TABLE public.production_capacity_weekly TO readonly_user;


--
-- TOC entry 5330 (class 0 OID 0)
-- Dependencies: 382
-- Name: SEQUENCE production_capacity_weekly_id_seq; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON SEQUENCE public.production_capacity_weekly_id_seq TO readonly_user;


--
-- TOC entry 5331 (class 0 OID 0)
-- Dependencies: 384
-- Name: TABLE production_capacity_weekly_totals; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON TABLE public.production_capacity_weekly_totals TO ai_readonly;
GRANT SELECT ON TABLE public.production_capacity_weekly_totals TO readonly_user;


--
-- TOC entry 5332 (class 0 OID 0)
-- Dependencies: 315
-- Name: TABLE project_assignments; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON TABLE public.project_assignments TO ai_readonly;
GRANT SELECT ON TABLE public.project_assignments TO readonly_user;


--
-- TOC entry 5334 (class 0 OID 0)
-- Dependencies: 314
-- Name: SEQUENCE project_assignments_id_seq; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON SEQUENCE public.project_assignments_id_seq TO readonly_user;


--
-- TOC entry 5335 (class 0 OID 0)
-- Dependencies: 302
-- Name: TABLE project_categories; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON TABLE public.project_categories TO ai_readonly;
GRANT SELECT ON TABLE public.project_categories TO readonly_user;


--
-- TOC entry 5337 (class 0 OID 0)
-- Dependencies: 301
-- Name: SEQUENCE project_categories_id_seq; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON SEQUENCE public.project_categories_id_seq TO readonly_user;


--
-- TOC entry 5338 (class 0 OID 0)
-- Dependencies: 299
-- Name: TABLE project_classification; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON TABLE public.project_classification TO ai_readonly;
GRANT SELECT ON TABLE public.project_classification TO readonly_user;


--
-- TOC entry 5340 (class 0 OID 0)
-- Dependencies: 298
-- Name: SEQUENCE project_classification_id_seq; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON SEQUENCE public.project_classification_id_seq TO readonly_user;


--
-- TOC entry 5341 (class 0 OID 0)
-- Dependencies: 364
-- Name: TABLE project_contacts; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON TABLE public.project_contacts TO ai_readonly;
GRANT SELECT ON TABLE public.project_contacts TO readonly_user;


--
-- TOC entry 5343 (class 0 OID 0)
-- Dependencies: 363
-- Name: SEQUENCE project_contacts_id_seq; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON SEQUENCE public.project_contacts_id_seq TO readonly_user;


--
-- TOC entry 5344 (class 0 OID 0)
-- Dependencies: 287
-- Name: TABLE project_employee; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON TABLE public.project_employee TO ai_readonly;
GRANT SELECT ON TABLE public.project_employee TO readonly_user;


--
-- TOC entry 5345 (class 0 OID 0)
-- Dependencies: 317
-- Name: TABLE project_name_history; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON TABLE public.project_name_history TO ai_readonly;
GRANT SELECT ON TABLE public.project_name_history TO readonly_user;


--
-- TOC entry 5347 (class 0 OID 0)
-- Dependencies: 316
-- Name: SEQUENCE project_name_history_id_seq; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON SEQUENCE public.project_name_history_id_seq TO readonly_user;


--
-- TOC entry 5349 (class 0 OID 0)
-- Dependencies: 282
-- Name: SEQUENCE projects_id_seq; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON SEQUENCE public.projects_id_seq TO readonly_user;


--
-- TOC entry 5350 (class 0 OID 0)
-- Dependencies: 331
-- Name: TABLE purchase_orders; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON TABLE public.purchase_orders TO ai_readonly;
GRANT SELECT ON TABLE public.purchase_orders TO readonly_user;


--
-- TOC entry 5352 (class 0 OID 0)
-- Dependencies: 330
-- Name: SEQUENCE purchase_orders_id_seq; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON SEQUENCE public.purchase_orders_id_seq TO readonly_user;


--
-- TOC entry 5353 (class 0 OID 0)
-- Dependencies: 275
-- Name: TABLE quickbooks_customers; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON TABLE public.quickbooks_customers TO ai_readonly;
GRANT SELECT ON TABLE public.quickbooks_customers TO readonly_user;


--
-- TOC entry 5355 (class 0 OID 0)
-- Dependencies: 344
-- Name: SEQUENCE quickbooks_customers_id_seq; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON SEQUENCE public.quickbooks_customers_id_seq TO readonly_user;


--
-- TOC entry 5356 (class 0 OID 0)
-- Dependencies: 381
-- Name: TABLE sms_sync_state; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON TABLE public.sms_sync_state TO ai_readonly;
GRANT SELECT ON TABLE public.sms_sync_state TO readonly_user;


--
-- TOC entry 5357 (class 0 OID 0)
-- Dependencies: 291
-- Name: TABLE status; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON TABLE public.status TO ai_readonly;
GRANT SELECT ON TABLE public.status TO readonly_user;


--
-- TOC entry 5360 (class 0 OID 0)
-- Dependencies: 321
-- Name: TABLE supplies; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON TABLE public.supplies TO ai_readonly;
GRANT SELECT ON TABLE public.supplies TO readonly_user;


--
-- TOC entry 5362 (class 0 OID 0)
-- Dependencies: 320
-- Name: SEQUENCE supplies_id_seq; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON SEQUENCE public.supplies_id_seq TO readonly_user;


--
-- TOC entry 5363 (class 0 OID 0)
-- Dependencies: 335
-- Name: TABLE tags; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON TABLE public.tags TO ai_readonly;
GRANT SELECT ON TABLE public.tags TO readonly_user;


--
-- TOC entry 5365 (class 0 OID 0)
-- Dependencies: 334
-- Name: SEQUENCE tags_id_seq; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON SEQUENCE public.tags_id_seq TO readonly_user;


--
-- TOC entry 5366 (class 0 OID 0)
-- Dependencies: 305
-- Name: TABLE task_assignments; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON TABLE public.task_assignments TO ai_readonly;
GRANT SELECT ON TABLE public.task_assignments TO readonly_user;


--
-- TOC entry 5367 (class 0 OID 0)
-- Dependencies: 387
-- Name: TABLE task_overruns; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON TABLE public.task_overruns TO ai_readonly;
GRANT SELECT ON TABLE public.task_overruns TO readonly_user;


--
-- TOC entry 5368 (class 0 OID 0)
-- Dependencies: 388
-- Name: TABLE task_forecasts; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON TABLE public.task_forecasts TO ai_readonly;
GRANT SELECT ON TABLE public.task_forecasts TO readonly_user;


--
-- TOC entry 5369 (class 0 OID 0)
-- Dependencies: 272
-- Name: TABLE task_list_raw; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON TABLE public.task_list_raw TO ai_readonly;
GRANT SELECT ON TABLE public.task_list_raw TO readonly_user;


--
-- TOC entry 5371 (class 0 OID 0)
-- Dependencies: 273
-- Name: SEQUENCE task_list_raw_id_seq; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON SEQUENCE public.task_list_raw_id_seq TO readonly_user;


--
-- TOC entry 5372 (class 0 OID 0)
-- Dependencies: 337
-- Name: TABLE task_tags; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON TABLE public.task_tags TO ai_readonly;
GRANT SELECT ON TABLE public.task_tags TO readonly_user;


--
-- TOC entry 5374 (class 0 OID 0)
-- Dependencies: 336
-- Name: SEQUENCE task_tags_id_seq; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON SEQUENCE public.task_tags_id_seq TO readonly_user;


--
-- TOC entry 5375 (class 0 OID 0)
-- Dependencies: 350
-- Name: TABLE task_time_allocation; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON TABLE public.task_time_allocation TO ai_readonly;
GRANT SELECT ON TABLE public.task_time_allocation TO readonly_user;


--
-- TOC entry 5377 (class 0 OID 0)
-- Dependencies: 349
-- Name: SEQUENCE task_time_allocation_id_seq; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON SEQUENCE public.task_time_allocation_id_seq TO readonly_user;


--
-- TOC entry 5378 (class 0 OID 0)
-- Dependencies: 279
-- Name: TABLE task_type; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON TABLE public.task_type TO ai_readonly;
GRANT SELECT ON TABLE public.task_type TO readonly_user;


--
-- TOC entry 5380 (class 0 OID 0)
-- Dependencies: 278
-- Name: SEQUENCE task_type_id_seq; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON SEQUENCE public.task_type_id_seq TO readonly_user;


--
-- TOC entry 5381 (class 0 OID 0)
-- Dependencies: 390
-- Name: TABLE task_week_plan; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON TABLE public.task_week_plan TO ai_readonly;
GRANT SELECT ON TABLE public.task_week_plan TO readonly_user;


--
-- TOC entry 5383 (class 0 OID 0)
-- Dependencies: 389
-- Name: SEQUENCE task_week_plan_id_seq; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON SEQUENCE public.task_week_plan_id_seq TO readonly_user;


--
-- TOC entry 5384 (class 0 OID 0)
-- Dependencies: 281
-- Name: TABLE tasks; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON TABLE public.tasks TO ai_readonly;
GRANT SELECT ON TABLE public.tasks TO readonly_user;


--
-- TOC entry 5386 (class 0 OID 0)
-- Dependencies: 280
-- Name: SEQUENCE tasks_id_seq; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON SEQUENCE public.tasks_id_seq TO readonly_user;


--
-- TOC entry 5387 (class 0 OID 0)
-- Dependencies: 366
-- Name: TABLE text_messages; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON TABLE public.text_messages TO ai_readonly;
GRANT SELECT ON TABLE public.text_messages TO readonly_user;


--
-- TOC entry 5388 (class 0 OID 0)
-- Dependencies: 313
-- Name: TABLE time_logs; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON TABLE public.time_logs TO ai_readonly;
GRANT SELECT ON TABLE public.time_logs TO readonly_user;


--
-- TOC entry 5390 (class 0 OID 0)
-- Dependencies: 312
-- Name: SEQUENCE time_logs_id_seq; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON SEQUENCE public.time_logs_id_seq TO readonly_user;


--
-- TOC entry 5391 (class 0 OID 0)
-- Dependencies: 300
-- Name: TABLE timer_sessions; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON TABLE public.timer_sessions TO ai_readonly;
GRANT SELECT ON TABLE public.timer_sessions TO readonly_user;


--
-- TOC entry 5392 (class 0 OID 0)
-- Dependencies: 309
-- Name: TABLE timers; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON TABLE public.timers TO ai_readonly;
GRANT SELECT ON TABLE public.timers TO readonly_user;


--
-- TOC entry 5394 (class 0 OID 0)
-- Dependencies: 308
-- Name: SEQUENCE timers_id_seq; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON SEQUENCE public.timers_id_seq TO readonly_user;


--
-- TOC entry 5395 (class 0 OID 0)
-- Dependencies: 311
-- Name: TABLE user_timers; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON TABLE public.user_timers TO ai_readonly;
GRANT SELECT ON TABLE public.user_timers TO readonly_user;


--
-- TOC entry 5396 (class 0 OID 0)
-- Dependencies: 329
-- Name: TABLE vendor_supplies; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON TABLE public.vendor_supplies TO ai_readonly;
GRANT SELECT ON TABLE public.vendor_supplies TO readonly_user;


--
-- TOC entry 5398 (class 0 OID 0)
-- Dependencies: 328
-- Name: SEQUENCE vendor_supplies_id_seq; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON SEQUENCE public.vendor_supplies_id_seq TO readonly_user;


--
-- TOC entry 5399 (class 0 OID 0)
-- Dependencies: 327
-- Name: TABLE vendors; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON TABLE public.vendors TO ai_readonly;
GRANT SELECT ON TABLE public.vendors TO readonly_user;


--
-- TOC entry 5401 (class 0 OID 0)
-- Dependencies: 326
-- Name: SEQUENCE vendors_id_seq; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON SEQUENCE public.vendors_id_seq TO readonly_user;


--
-- TOC entry 5404 (class 0 OID 0)
-- Dependencies: 358
-- Name: TABLE waiting_for; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON TABLE public.waiting_for TO ai_readonly;
GRANT SELECT ON TABLE public.waiting_for TO readonly_user;


--
-- TOC entry 5405 (class 0 OID 0)
-- Dependencies: 357
-- Name: SEQUENCE waiting_for_id_seq; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON SEQUENCE public.waiting_for_id_seq TO readonly_user;


--
-- TOC entry 5406 (class 0 OID 0)
-- Dependencies: 293
-- Name: TABLE work_assignment; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON TABLE public.work_assignment TO ai_readonly;
GRANT SELECT ON TABLE public.work_assignment TO readonly_user;


--
-- TOC entry 5408 (class 0 OID 0)
-- Dependencies: 292
-- Name: SEQUENCE work_assignment_id_seq; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON SEQUENCE public.work_assignment_id_seq TO readonly_user;


--
-- TOC entry 5409 (class 0 OID 0)
-- Dependencies: 295
-- Name: TABLE work_category; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON TABLE public.work_category TO ai_readonly;
GRANT SELECT ON TABLE public.work_category TO readonly_user;


--
-- TOC entry 5411 (class 0 OID 0)
-- Dependencies: 294
-- Name: SEQUENCE work_category_id_seq; Type: ACL; Schema: public; Owner: clickup
--

GRANT SELECT ON SEQUENCE public.work_category_id_seq TO readonly_user;


--
-- TOC entry 2698 (class 826 OID 687747)
-- Name: DEFAULT PRIVILEGES FOR SEQUENCES; Type: DEFAULT ACL; Schema: public; Owner: clickup
--

ALTER DEFAULT PRIVILEGES FOR ROLE clickup IN SCHEMA public GRANT SELECT ON SEQUENCES TO readonly_user;


--
-- TOC entry 2697 (class 826 OID 679851)
-- Name: DEFAULT PRIVILEGES FOR TABLES; Type: DEFAULT ACL; Schema: public; Owner: clickup
--

ALTER DEFAULT PRIVILEGES FOR ROLE clickup IN SCHEMA public GRANT SELECT ON TABLES TO ai_readonly;
ALTER DEFAULT PRIVILEGES FOR ROLE clickup IN SCHEMA public GRANT SELECT ON TABLES TO readonly_user;


-- Completed on 2025-11-12 13:06:00

--
-- PostgreSQL database dump complete
--

