BEGIN;
CREATE SCHEMA webos_childcare;

-- Shape, ordered membership and primitive values each have their own
-- visibility periods. No object, array or portable project is stored as a value.
CREATE TABLE webos_childcare.field_fact (
    subject text, item uuid, path text[] CHECK (cardinality(path)<=28 AND octet_length(path::text)<=1050),
    since bigint, until bigint, slot integer CHECK(slot>0),
    kind text NOT NULL CHECK(kind IN ('object','array','scalar','date','time','money')),
    value jsonb, civil_day date, clock_time time, minor bigint,
    PRIMARY KEY(subject,item,path,since),
    FOREIGN KEY(subject,item) REFERENCES webos_files.item,
    FOREIGN KEY(subject,item,since) REFERENCES webos_files.revision(subject,id,ordinal) DEFERRABLE INITIALLY DEFERRED,
    FOREIGN KEY(subject,item,until) REFERENCES webos_files.revision(subject,id,ordinal) DEFERRABLE INITIALLY DEFERRED,
    CHECK(until>since),
    CHECK(CASE WHEN kind='scalar' THEN value IS NOT NULL AND jsonb_typeof(value) IN ('string','number','boolean','null')
        ELSE value IS NULL END),
    CHECK((kind='date')=(civil_day IS NOT NULL)),
    CHECK((kind='time')=(clock_time IS NOT NULL)),
    CHECK((kind='money')=(minor IS NOT NULL)),
    CHECK(abs(minor::numeric)<=9007199254740991)
);
CREATE UNIQUE INDEX childcare_current_field ON webos_childcare.field_fact(subject,item,path) WHERE until IS NULL;

-- A sibling center can use the same relative attachment path independently.
CREATE TABLE webos_childcare.attachment (
    subject text, item uuid, center text, path text, digest text NOT NULL REFERENCES webos_files.content,
    PRIMARY KEY(subject,item,center,path),
    FOREIGN KEY(subject,item) REFERENCES webos_files.item
);
CREATE TABLE webos_childcare.attachment_period (
    subject text, item uuid, center text, path text, since bigint, until bigint,
    PRIMARY KEY(subject,item,center,path,since),
    FOREIGN KEY(subject,item,center,path) REFERENCES webos_childcare.attachment,
    FOREIGN KEY(subject,item,since) REFERENCES webos_files.revision(subject,id,ordinal) DEFERRABLE INITIALLY DEFERRED,
    FOREIGN KEY(subject,item,until) REFERENCES webos_files.revision(subject,id,ordinal) DEFERRABLE INITIALLY DEFERRED,
    CHECK(until>since)
);
CREATE UNIQUE INDEX childcare_current_attachment ON webos_childcare.attachment_period(subject,item,center,path) WHERE until IS NULL;

-- The accepting Files revision provides the immutable signed actor. The
-- portable display name and station label are never identity credentials.
CREATE TABLE webos_childcare.pickup_decision (
    subject text, item uuid, center text, decision text, day date NOT NULL,
    student text NOT NULL, guardian text NOT NULL, revision bigint NOT NULL,
    event_digest text NOT NULL CHECK(event_digest ~ '^[0-9a-f]{64}$'),
    source text NOT NULL CHECK(source IN ('imported','recorded')),
    PRIMARY KEY(subject,item,center,decision),
    FOREIGN KEY(subject,item,revision) REFERENCES webos_files.revision(subject,id,ordinal)
);
ALTER TABLE webos_childcare.field_fact ENABLE ROW LEVEL SECURITY;
ALTER TABLE webos_childcare.attachment ENABLE ROW LEVEL SECURITY;
ALTER TABLE webos_childcare.attachment_period ENABLE ROW LEVEL SECURITY;
ALTER TABLE webos_childcare.pickup_decision ENABLE ROW LEVEL SECURITY;

CREATE FUNCTION webos_childcare.centers(doc jsonb) RETURNS TABLE(center text,profile jsonb,book jsonb)
LANGUAGE sql IMMUTABLE SET search_path=pg_catalog AS $$
    SELECT '@primary',doc->'center',doc
    UNION ALL SELECT e#>>'{center,id}',e->'center',e->'document'
    FROM jsonb_array_elements(doc->'centers') e
$$;

CREATE FUNCTION webos_childcare.guardian_name(g jsonb) RETURNS text
LANGUAGE sql IMMUTABLE SET search_path=pg_catalog AS $$
    SELECT coalesce(nullif(btrim(concat_ws(' ',coalesce(nullif(g->>'preferredName',''),nullif(g->>'firstName','')),
                                                           nullif(g->>'lastName',''))),''),'Unnamed')
$$;

CREATE FUNCTION webos_childcare.pickup_rules(doc jsonb) RETURNS TABLE(center text,guardian text,student text,display_name text)
LANGUAGE sql IMMUTABLE SET search_path=pg_catalog AS $$
    SELECT c.center,g->>'id',s,webos_childcare.guardian_name(g)
    FROM webos_childcare.centers(doc) c CROSS JOIN LATERAL jsonb_array_elements(c.book#>'{collections,guardians}') g
    CROSS JOIN LATERAL jsonb_array_elements_text(g->'studentIds') s
    WHERE g->'canPickup'='true'
$$;

CREATE FUNCTION webos_childcare.checkout_events(doc jsonb)
RETURNS TABLE(center text,day date,student text,decision text,guardian text,display_name text,event_digest text,legacy boolean)
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
    SELECT c.center,substring(a.key from 12)::date,r->>'studentId',
        coalesce(e->>'pickupId','legacy:'||encode(sha256(convert_to(jsonb_build_array(a.key,r->>'studentId',e)::text,'UTF8')),'hex')),
        e->>'pickupGuardianId',e->>'person',encode(sha256(convert_to(e::text,'UTF8')),'hex'),NOT e?'pickupId'
    FROM webos_childcare.centers(doc) c
    CROSS JOIN LATERAL jsonb_each(c.book->'collections') a
    CROSS JOIN LATERAL jsonb_array_elements(a.value) r
    CROSS JOIN LATERAL jsonb_array_elements(r->'events') e
    WHERE a.key LIKE 'attendance:%' AND r->>'kind'='student' AND e->>'type'='out'
$$;

CREATE FUNCTION webos_childcare.valid_register(doc jsonb) RETURNS void
LANGUAGE plpgsql STABLE SET search_path=pg_catalog AS $$
DECLARE c record; p record; r jsonb; e jsonb; event_type text; at_time time; last_time time; present boolean;
        currency text; amount numeric;
BEGIN
    IF doc->'app' IS DISTINCT FROM '"childcare"' OR doc->'version' IS DISTINCT FROM '1'
       OR (doc ? 'projectId' AND (jsonb_typeof(doc->'projectId')<>'string'
            OR coalesce(doc->>'projectId','') !~ '^[A-Za-z0-9_-]{1,128}$'))
       OR (doc ? 'centers' AND (jsonb_typeof(doc->'centers')<>'array' OR
            (jsonb_array_length(doc->'centers')>0 AND NOT doc?'center')))
       OR EXISTS(SELECT FROM jsonb_array_elements(doc->'centers') x WHERE x->'center' IS NULL
            OR x->'document' IS NULL OR (x->'document') ?| ARRAY['center','centers'])
    THEN RAISE EXCEPTION 'Invalid Childcare project'; END IF;
    IF EXISTS(SELECT FROM webos_childcare.centers(doc) x WHERE x.profile IS NOT NULL GROUP BY x.profile->>'id' HAVING count(*)>1)
       OR EXISTS(SELECT FROM webos_childcare.centers(doc) x WHERE x.profile IS NOT NULL GROUP BY lower(x.profile->>'name') HAVING count(*)>1)
    THEN RAISE EXCEPTION 'Duplicate Childcare center'; END IF;
    FOR c IN SELECT * FROM webos_childcare.centers(doc) LOOP
        currency:=coalesce(c.book#>>'{settings,currency}','USD');
        IF c.book->'format' IS DISTINCT FROM '"childcare-backup"'
           OR jsonb_typeof(c.book->'files') IS DISTINCT FROM 'object'
           OR jsonb_typeof(c.book->'settings') IS DISTINCT FROM 'object'
           OR jsonb_typeof(c.book->'collections') IS DISTINCT FROM 'object' OR currency !~ '^[A-Z]{3}$'
           OR (c.profile IS NOT NULL AND (
                coalesce(c.profile->>'id','') !~ '^[A-Za-z0-9_-]{1,128}$'
                OR length(coalesce(btrim(c.profile->>'name'),'')) NOT BETWEEN 1 AND 80
                OR btrim(c.profile->>'name') IS DISTINCT FROM c.profile->>'name'
                OR NOT EXISTS(SELECT FROM pg_timezone_names t WHERE t.name=c.profile->>'zone')))
        THEN RAISE EXCEPTION 'Invalid Childcare center or register fields'; END IF;
        FOR p IN SELECT key AS name,value AS rows FROM jsonb_each(c.book->'collections') LOOP
            IF jsonb_typeof(p.rows) IS DISTINCT FROM 'array'
               OR (p.name NOT IN ('students','guardians','rooms','staff','events','menus','plans','invoices','payments','announcements','threads')
                 AND p.name !~ '^messages:[A-Za-z0-9]{1,40}$'
                 AND NOT (p.name ~ '^(attendance|activities):[0-9]{4}-[0-9]{2}-[0-9]{2}$'
                     AND pg_input_is_valid(split_part(p.name,':',2),'date')))
            THEN RAISE EXCEPTION 'Unknown Childcare collection or invalid day'; END IF;
            IF EXISTS(SELECT FROM jsonb_array_elements(p.rows) v
                GROUP BY v->>'id' HAVING count(*)>1 OR coalesce(v->>'id','') !~ '^[A-Za-z0-9_-]{1,128}$')
            THEN RAISE EXCEPTION 'Missing or duplicate Childcare record identity'; END IF;
        END LOOP;
        IF EXISTS(SELECT FROM jsonb_array_elements(c.book#>'{collections,guardians}') g
            CROSS JOIN LATERAL jsonb_array_elements_text(g->'studentIds') s
            WHERE NOT EXISTS(SELECT FROM jsonb_array_elements(c.book#>'{collections,students}') k WHERE k->>'id'=s))
           OR EXISTS(SELECT FROM jsonb_array_elements(c.book#>'{collections,guardians}') g
                CROSS JOIN LATERAL jsonb_array_elements_text(g->'studentIds') s GROUP BY g->>'id',s HAVING count(*)>1)
        THEN RAISE EXCEPTION 'A guardian link must identify one child in the same center'; END IF;
        FOR p IN SELECT key AS name,value AS rows FROM jsonb_each(c.book->'collections') WHERE key LIKE 'attendance:%' LOOP
            FOR r IN SELECT value FROM jsonb_array_elements(p.rows) LOOP
                IF jsonb_typeof(r->'events') IS DISTINCT FROM 'array' OR NOT (
                    CASE r->>'kind' WHEN 'student' THEN r->>'id'='s-'||(r->>'studentId') AND EXISTS(
                        SELECT FROM jsonb_array_elements(c.book#>'{collections,students}') v WHERE v->>'id'=r->>'studentId')
                    WHEN 'staff' THEN r->>'id'='t-'||(r->>'staffId') AND EXISTS(
                        SELECT FROM jsonb_array_elements(c.book#>'{collections,staff}') v WHERE v->>'id'=r->>'staffId')
                    ELSE false END) IS TRUE
                THEN RAISE EXCEPTION 'Attendance must identify a person in the same center'; END IF;
                present:=false; last_time:=NULL;
                FOR e IN SELECT value FROM jsonb_array_elements(r->'events') LOOP
                    event_type:=e->>'type';
                    IF coalesce(e->>'at','') !~ '^([01][0-9]|2[0-3]):[0-5][0-9]$'
                       OR (CASE event_type WHEN 'in' THEN present WHEN 'move' THEN NOT present
                            WHEN 'out' THEN NOT present ELSE true END)
                       OR (e ?| ARRAY['pickupId','pickupGuardianId','correction'] AND (event_type<>'out' OR r->>'kind'<>'student'))
                       OR ((e?'pickupId')<>(e?'pickupGuardianId'))
                       OR (e?'pickupId' AND (coalesce(e->>'pickupId','') !~ '^[A-Za-z0-9_-]{1,128}$'
                           OR coalesce(e->>'pickupGuardianId','') !~ '^[A-Za-z0-9_-]{1,128}$'))
                       OR (e?'correction' AND (length(btrim(coalesce(e#>>'{correction,reason}',''))) NOT BETWEEN 1 AND 500
                           OR NOT coalesce(pg_input_is_valid(e#>>'{correction,recordedAt}','timestamptz'),false)))
                    THEN RAISE EXCEPTION 'Invalid attendance event or correction'; END IF;
                    at_time:=(e->>'at')::time;
                    IF last_time>at_time THEN RAISE EXCEPTION 'Attendance events must be in time order'; END IF;
                    last_time:=at_time;
                    present:=event_type<>'out';
                END LOOP;
            END LOOP;
        END LOOP;
        FOR e IN SELECT value FROM jsonb_path_query(c.book,'$.collections.**.amountCents') value LOOP
            IF e='null' THEN CONTINUE; END IF;
            IF jsonb_typeof(e)<>'number' THEN RAISE EXCEPTION 'Tuition amounts require integer cents'; END IF;
            amount:=e::numeric;
            IF amount<>trunc(amount) OR abs(amount)>9007199254740991
                OR (currency=ANY(ARRAY['JPY','KRW','VND','CLP']) AND mod(amount,100)<>0)
            THEN RAISE EXCEPTION 'Tuition requires exact supported currency amounts'; END IF;
        END LOOP;
    END LOOP;
END;
$$;

CREATE FUNCTION webos_childcare.fragments(doc jsonb)
RETURNS TABLE(path text[],slot integer,kind text,value jsonb)
LANGUAGE sql IMMUTABLE SET search_path=pg_catalog AS $$
    WITH RECURSIVE tree(path,slot,data) AS (
        SELECT ARRAY[]::text[],NULL::integer,doc
        UNION ALL
        SELECT t.path||e.key,e.slot,e.data FROM tree t
        CROSS JOIN LATERAL (
            SELECT 'k:'||k,NULL::integer,v
                FROM jsonb_each(CASE WHEN jsonb_typeof(t.data)='object' THEN t.data ELSE '{}' END) x(k,v)
            UNION ALL
            SELECT CASE
                WHEN v->>'id' ~ '^[A-Za-z0-9_-]{1,128}$' AND count(*) OVER(PARTITION BY v->>'id')=1 THEN 'i:'||(v->>'id')
                WHEN t.path[cardinality(t.path)]='k:centers' AND v#>>'{center,id}' ~ '^[A-Za-z0-9_-]{1,128}$' THEN 'c:'||(v#>>'{center,id}')
                WHEN v->>'pickupId' ~ '^[A-Za-z0-9_-]{1,128}$' THEN 'p:'||(v->>'pickupId')
                WHEN t.path[cardinality(t.path)]=ANY(ARRAY['k:studentIds','k:roomIds']) AND v#>>'{}' ~ '^[A-Za-z0-9_-]{1,128}$'
                    AND count(*) OVER(PARTITION BY v)=1 THEN 'm:'||(v#>>'{}')
                ELSE 'n:'||n::text END,n::integer,v
                FROM jsonb_array_elements(CASE WHEN jsonb_typeof(t.data)='array' THEN t.data ELSE '[]' END) WITH ORDINALITY x(v,n)
        ) e(key,slot,data)
        WHERE cardinality(t.path)<29
    )
    SELECT t.path,t.slot,CASE
        WHEN jsonb_typeof(t.data) IN ('object','array') THEN jsonb_typeof(t.data)
        WHEN t.path[cardinality(t.path)]=ANY(ARRAY['k:date','k:birthday','k:startDate','k:endDate','k:dueDate','k:issueDate','k:hireDate'])
             AND t.data#>>'{}' ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' AND pg_input_is_valid(t.data#>>'{}','date') THEN 'date'
        WHEN t.path[cardinality(t.path)]='k:at' AND t.data#>>'{}' ~ '^([01][0-9]|2[0-3]):[0-5][0-9]$' THEN 'time'
        WHEN t.path[cardinality(t.path)]='k:amountCents' AND jsonb_typeof(t.data)='number' THEN 'money'
        ELSE 'scalar' END,t.data
    FROM tree t
$$;

CREATE FUNCTION webos_childcare.attachment_refs(book jsonb) RETURNS TABLE(path text,size jsonb)
LANGUAGE sql IMMUTABLE SET search_path=pg_catalog AS $$
    WITH RECURSIVE nodes(v) AS (
        VALUES(jsonb_build_array(book->'collections',book->'settings'))
        UNION ALL
        SELECT child.v FROM nodes n CROSS JOIN LATERAL (
            SELECT value FROM jsonb_each(CASE WHEN jsonb_typeof(n.v)='object' THEN n.v ELSE '{}' END)
            UNION ALL
            SELECT value FROM jsonb_array_elements(CASE WHEN jsonb_typeof(n.v)='array' THEN n.v ELSE '[]' END)
        ) child(v)
        WHERE NOT (coalesce(jsonb_typeof(n.v->'path'),'')='string' AND coalesce(jsonb_typeof(n.v->'name'),'')='string')
    ), refs AS (
        SELECT v FROM nodes WHERE jsonb_typeof(v->'path')='string' AND jsonb_typeof(v->'name')='string'
    )
    SELECT v->>'path',v->'size' FROM refs
    UNION ALL SELECT v->>'thumb',v->'thumbSize' FROM refs WHERE nullif(v->>'thumb','') IS NOT NULL
$$;

CREATE FUNCTION webos_childcare.store_attachments(who text,file_id uuid,edition bigint,doc jsonb)
RETURNS void LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE ref record; raw bytea; checksum text;
BEGIN
    FOR ref IN
        WITH declared AS (
            SELECT c.center,r.path,r.size FROM webos_childcare.centers(doc) c
            CROSS JOIN LATERAL webos_childcare.attachment_refs(c.book) r
        ), explicit AS (
            SELECT c.center,f.key AS path,f.value AS encoded FROM webos_childcare.centers(doc) c
            CROSS JOIN LATERAL jsonb_each(c.book->'files') f
        )
        SELECT center,path,min(d.size::text)::jsonb AS size,e.encoded,
               count(d.size)=count(*) AND count(DISTINCT d.size)=1 AS valid_size
        FROM declared d FULL JOIN explicit e USING(center,path) GROUP BY center,path,e.encoded
    LOOP
        IF NOT ref.valid_size OR jsonb_typeof(ref.size) IS DISTINCT FROM 'number'
           OR jsonb_typeof(ref.encoded) IS DISTINCT FROM 'string'
           OR octet_length(ref.path)>256 OR ref.path !~ '^(media|students|messages|staff|school)/[A-Za-z0-9_-]{1,128}/[A-Za-z0-9_ .-]{1,120}$'
           OR strpos(ref.path,'..')>0 THEN
            RAISE EXCEPTION 'Missing, unreferenced or unsafe Childcare attachment';
        END IF;
        raw:=decode(ref.encoded#>>'{}','base64');
        IF octet_length(raw)>26214400 OR ref.size IS DISTINCT FROM to_jsonb(octet_length(raw))
           OR replace(encode(raw,'base64'),chr(10),'') IS DISTINCT FROM ref.encoded#>>'{}' THEN
            RAISE EXCEPTION 'Childcare attachment bytes differ from submitted metadata';
        END IF;
        checksum:=encode(sha256(raw),'hex');
        IF EXISTS(SELECT FROM webos_childcare.attachment a WHERE (a.subject,a.item,a.center,a.path)=(who,file_id,ref.center,ref.path)
                  AND a.digest<>checksum) THEN
            RAISE EXCEPTION 'A replacement file needs a new attachment path' USING ERRCODE='WF409';
        END IF;
        INSERT INTO webos_files.content(bytes) VALUES(raw) ON CONFLICT(digest) DO NOTHING;
        IF NOT EXISTS(SELECT FROM webos_files.content c WHERE c.digest=checksum AND c.bytes=raw) THEN
            RAISE EXCEPTION 'Childcare attachment digest differs from the original';
        END IF;
        INSERT INTO webos_childcare.attachment VALUES(who,file_id,ref.center,ref.path,checksum) ON CONFLICT DO NOTHING;
    END LOOP;
    UPDATE webos_childcare.attachment_period a SET until=edition
    WHERE (a.subject,a.item)=(who,file_id) AND a.until IS NULL AND NOT EXISTS(
        SELECT FROM webos_childcare.centers(doc) c WHERE c.center=a.center AND (c.book->'files')?a.path);
    INSERT INTO webos_childcare.attachment_period(subject,item,center,path,since)
    SELECT who,file_id,c.center,f.path,edition FROM webos_childcare.centers(doc) c
    CROSS JOIN LATERAL jsonb_object_keys(c.book->'files') f(path)
    WHERE NOT EXISTS(SELECT FROM webos_childcare.attachment_period a
        WHERE (a.subject,a.item,a.center,a.path)=(who,file_id,c.center,f.path) AND a.until IS NULL);
END;
$$;

CREATE FUNCTION webos_childcare.read_attachments(who text,file_id uuid,edition bigint,scope text) RETURNS jsonb
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
    SELECT coalesce(jsonb_object_agg(p.path,replace(encode(c.bytes,'base64'),chr(10),'')),'{}')
    FROM webos_childcare.attachment_period p JOIN webos_childcare.attachment a USING(subject,item,center,path)
    JOIN webos_files.content c ON c.digest=a.digest
    WHERE (p.subject,p.item,p.center)=(who,file_id,scope) AND p.since<=edition AND (p.until IS NULL OR p.until>edition)
$$;

CREATE FUNCTION webos_childcare.portable_files(doc jsonb,who text,file_id uuid,edition bigint) RETURNS jsonb
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
    SELECT (doc||jsonb_build_object('files',webos_childcare.read_attachments(who,file_id,edition,'@primary')))
        || CASE WHEN doc?'centers' THEN jsonb_build_object('centers',(
            SELECT coalesce(jsonb_agg(jsonb_set(x,'{document,files}',
                webos_childcare.read_attachments(who,file_id,edition,x#>>'{center,id}')) ORDER BY n),'[]')
            FROM jsonb_array_elements(doc->'centers') WITH ORDINALITY e(x,n))) ELSE '{}' END
$$;

CREATE FUNCTION webos_childcare.without_files(doc jsonb) RETURNS jsonb
LANGUAGE sql IMMUTABLE SET search_path=pg_catalog AS $$
    SELECT (doc-'files') || CASE WHEN doc?'centers' THEN jsonb_build_object('centers',(
        SELECT coalesce(jsonb_agg(jsonb_set(x,'{document}',(x->'document')-'files') ORDER BY n),'[]')
        FROM jsonb_array_elements(doc->'centers') WITH ORDINALITY e(x,n))) ELSE '{}' END
$$;

CREATE FUNCTION webos_childcare.read_fields(who text,file_id uuid,edition bigint)
RETURNS jsonb LANGUAGE plpgsql STABLE SET search_path=pg_catalog SET jit=off AS $$
DECLARE rows jsonb; layer jsonb:='{}'; depth integer; height integer;
BEGIN
    SELECT max(cardinality(n.path)),jsonb_agg(jsonb_build_object('path',n.path,'slot',n.slot,'kind',n.kind,'value',
        CASE n.kind WHEN 'date' THEN to_jsonb(to_char(n.civil_day,'YYYY-MM-DD'))
        WHEN 'time' THEN to_jsonb(to_char(DATE '2000-01-01'+n.clock_time,'HH24:MI'))
        WHEN 'money' THEN to_jsonb(n.minor) ELSE n.value END))
    INTO height,rows FROM webos_childcare.field_fact n
    WHERE (n.subject,n.item)=(who,file_id) AND n.since<=edition AND (n.until IS NULL OR n.until>edition);
    IF height IS NULL THEN RAISE EXCEPTION 'Missing accepted Childcare edition'; END IF;
    FOR depth IN REVERSE height..0 LOOP
        WITH nodes AS MATERIALIZED (SELECT * FROM jsonb_to_recordset(rows) AS n(path text[],slot integer,kind text,value jsonb)),
        children AS (
            SELECT n.path[1:depth] AS parent,
                jsonb_object_agg(substr(n.path[depth+1],3),layer->n.path::text) FILTER(WHERE n.slot IS NULL) AS object_members,
                jsonb_agg(layer->n.path::text ORDER BY n.slot) FILTER(WHERE n.slot IS NOT NULL) AS array_members
            FROM nodes n WHERE cardinality(n.path)=depth+1 GROUP BY 1
        )
        SELECT coalesce(jsonb_object_agg(n.path::text,CASE n.kind WHEN 'object' THEN coalesce(c.object_members,'{}')
                 WHEN 'array' THEN coalesce(c.array_members,'[]') ELSE coalesce(n.value,'null') END),'{}')
        INTO layer FROM nodes n LEFT JOIN children c ON c.parent=n.path WHERE cardinality(n.path)=depth;
    END LOOP;
    RETURN layer->'{}';
END;
$$;

CREATE FUNCTION webos_childcare.read_native(who text,file_id uuid,edition bigint) RETURNS jsonb
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
    SELECT webos_childcare.portable_files(webos_childcare.read_fields(who,file_id,edition),who,file_id,edition)
$$;

CREATE FUNCTION webos_childcare.write_native(who text,file_id uuid,edition bigint,doc jsonb)
RETURNS void LANGUAGE plpgsql SET search_path=pg_catalog SET jit=off AS $$
DECLARE old_doc jsonb;
BEGIN
    PERFORM webos_childcare.valid_register(doc);
    IF edition>1 THEN
        old_doc:=webos_childcare.read_fields(who,file_id,edition-1);
        IF old_doc->>'projectId' IS NOT NULL AND old_doc->>'projectId' IS DISTINCT FROM doc->>'projectId' THEN
            RAISE EXCEPTION 'Childcare project identity cannot change';
        END IF;
    END IF;
    WITH incoming AS MATERIALIZED (
        SELECT p.path,p.slot,p.kind,CASE WHEN p.kind='scalar' THEN coalesce(p.value,'null') END AS value,
            CASE WHEN p.kind='date' THEN (p.value#>>'{}')::date END AS civil_day,
            CASE WHEN p.kind='time' THEN (p.value#>>'{}')::time END AS clock_time,
            CASE WHEN p.kind='money' THEN p.value::numeric::bigint END AS minor
        FROM webos_childcare.fragments(webos_childcare.without_files(doc)) p
    ), ended AS (
        UPDATE webos_childcare.field_fact n SET until=edition
        WHERE (n.subject,n.item)=(who,file_id) AND n.until IS NULL AND NOT EXISTS(
            SELECT FROM incoming p WHERE p.path=n.path AND (n.slot,n.kind,n.value,n.civil_day,n.clock_time,n.minor)
                IS NOT DISTINCT FROM (p.slot,p.kind,p.value,p.civil_day,p.clock_time,p.minor))
        RETURNING n.path
    )
    INSERT INTO webos_childcare.field_fact(subject,item,path,since,slot,kind,value,civil_day,clock_time,minor)
    SELECT who,file_id,p.path,edition,p.slot,p.kind,p.value,p.civil_day,p.clock_time,p.minor
    FROM incoming p LEFT JOIN ended e USING(path) WHERE e.path IS NOT NULL OR NOT EXISTS(
        SELECT FROM webos_childcare.field_fact n WHERE (n.subject,n.item,n.path)=(who,file_id,p.path) AND n.until IS NULL);
    PERFORM webos_childcare.store_attachments(who,file_id,edition,doc);
EXCEPTION WHEN data_exception OR integrity_constraint_violation OR raise_exception THEN
    RAISE EXCEPTION 'Invalid Childcare register (%).',SQLERRM USING ERRCODE='22023';
END;
$$;

CREATE FUNCTION webos_childcare.capture_pickup_decisions() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog SET jit=off AS $$
DECLARE prior jsonb; candidate jsonb; decision_row record; authorized text; known integer;
BEGIN
    IF NEW.codec IS DISTINCT FROM 'childcare/1-json-1' THEN RETURN NEW; END IF;
    candidate:=webos_childcare.read_fields(NEW.subject,NEW.id,NEW.ordinal);
    IF NEW.actor<>NEW.subject AND NEW.ordinal>1 THEN
        prior:=webos_childcare.read_fields(NEW.subject,NEW.id,NEW.ordinal-1);
        IF EXISTS(SELECT * FROM webos_childcare.pickup_rules(candidate)
                  EXCEPT SELECT * FROM webos_childcare.pickup_rules(prior))
           OR EXISTS(SELECT * FROM webos_childcare.pickup_rules(prior)
                     EXCEPT SELECT * FROM webos_childcare.pickup_rules(candidate)) THEN
            RAISE EXCEPTION 'Only the register owner can change the approved pickup list' USING ERRCODE='42501';
        END IF;
    END IF;
    IF EXISTS(SELECT FROM webos_childcare.checkout_events(candidate) e GROUP BY e.center,e.decision HAVING count(*)>1) THEN
        RAISE EXCEPTION 'A pickup decision cannot apply to more than one checkout' USING ERRCODE='22023';
    END IF;
    IF EXISTS(
        SELECT FROM webos_childcare.pickup_decision p WHERE (p.subject,p.item)=(NEW.subject,NEW.id)
        AND NOT EXISTS(SELECT FROM webos_childcare.checkout_events(candidate) e
            WHERE (e.center,e.decision,e.day,e.student,e.event_digest)=(p.center,p.decision,p.day,p.student,p.event_digest))
    ) THEN RAISE EXCEPTION 'An accepted pickup cannot be edited or erased' USING ERRCODE='WF409'; END IF;
    FOR decision_row IN
        SELECT e.* FROM webos_childcare.checkout_events(candidate) e
        WHERE NOT EXISTS(SELECT FROM webos_childcare.pickup_decision p
          WHERE (p.subject,p.item,p.center,p.decision)=(NEW.subject,NEW.id,e.center,e.decision))
    LOOP
        IF decision_row.legacy AND NEW.ordinal>1 THEN
            RAISE EXCEPTION 'Choose an approved pickup before saving checkout' USING ERRCODE='42501';
        END IF;
        SELECT min(p.guardian),count(*) INTO authorized,known
        FROM webos_childcare.pickup_rules(candidate) p
        WHERE (p.center,p.student,p.display_name)=(decision_row.center,decision_row.student,decision_row.display_name)
          AND (decision_row.legacy OR p.guardian=decision_row.guardian);
        -- Export and explicitly granted copies can carry past decisions even
        -- after the guardian's approval is revoked. Recognition is limited to
        -- the exact accepted event for a register the importer may read.
        IF known=0 AND NEW.ordinal=1 AND candidate->>'projectId' IS NOT NULL THEN
            SELECT min(h.guardian),count(DISTINCT h.guardian) INTO authorized,known
            FROM webos_childcare.pickup_decision h
            JOIN webos_childcare.native_editions d ON (d.owner_subject,d.item,d.ordinal)=(h.subject,h.item,h.revision)
            WHERE d.document_key=candidate->>'projectId'
              AND (h.center,h.decision,h.day,h.student,h.event_digest)=
                  (decision_row.center,decision_row.decision,decision_row.day,decision_row.student,decision_row.event_digest)
              AND (h.subject=NEW.subject OR EXISTS(
                  SELECT FROM webos_teams.project p JOIN webos_teams.project_grant g USING(business,project)
                  JOIN webos_teams.member m ON (m.business,m.subject)=(g.business,g.subject)
                  WHERE (p.owner_subject,p.item,p.kind,g.subject,g.command)=
                        (h.subject,h.item,'childcare',NEW.subject,'childcare.read-project')));
        END IF;
        IF known<>1 THEN
            RAISE EXCEPTION 'That person is not approved to pick up this child in this center' USING ERRCODE='42501';
        END IF;
        INSERT INTO webos_childcare.pickup_decision VALUES(NEW.subject,NEW.id,decision_row.center,decision_row.decision,
            decision_row.day,decision_row.student,authorized,NEW.ordinal,decision_row.event_digest,
            CASE WHEN NEW.ordinal=1 THEN 'imported' ELSE 'recorded' END);
    END LOOP;
    RETURN NEW;
END;
$$;

CREATE TRIGGER z_childcare_pickup AFTER INSERT ON webos_files.revision
    FOR EACH ROW EXECUTE FUNCTION webos_childcare.capture_pickup_decisions();

CREATE VIEW webos_childcare.native_editions AS
    SELECT r.subject AS owner_subject,r.id AS item,r.ordinal,n.value#>>'{}' AS document_key
    FROM webos_files.revision r JOIN webos_childcare.field_fact n ON (n.subject,n.item,n.path)=(r.subject,r.id,ARRAY['k:projectId'])
        AND n.since<=r.ordinal AND (n.until IS NULL OR n.until>r.ordinal)
    WHERE r.codec='childcare/1-json-1';
INSERT INTO webos_files.project_codec VALUES('childcare/1-json-1','childcare','webos_childcare','write_native','read_native');
INSERT INTO webos_files.project_extension VALUES('.childcare','childcare/1-json-1');
INSERT INTO webos_teams.document_format VALUES('childcare','.childcare','webos_childcare.native_editions'::regclass);
INSERT INTO webos_teams.command VALUES('childcare','childcare.read-project'),('childcare','childcare.edit-project');
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA webos_childcare FROM PUBLIC;
COMMIT;
