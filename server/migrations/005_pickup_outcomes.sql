BEGIN;

CREATE TABLE webos_childcare.pickup_exception (
    subject text, item uuid, center text, decision text, day date NOT NULL,
    student text NOT NULL, revision bigint NOT NULL, event_digest text NOT NULL,
    source text NOT NULL CHECK(source IN ('recorded','imported')),
    PRIMARY KEY(subject,item,center,decision),
    FOREIGN KEY(subject,item,revision) REFERENCES webos_files.revision(subject,id,ordinal)
);
ALTER TABLE webos_childcare.pickup_exception ENABLE ROW LEVEL SECURITY;

CREATE FUNCTION webos_childcare.pickup_exception_events(doc jsonb)
RETURNS TABLE(center text,day date,student text,decision text,event jsonb,event_digest text,valid boolean)
LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
    SELECT c.center,substring(a.key from 12)::date,r->>'studentId',e->>'id',e,
        encode(sha256(convert_to(e::text,'UTF8')),'hex'),
        CASE WHEN jsonb_typeof(e)='object' THEN
        (r->>'kind'='student' AND e-'id'-'at'-'outcome'-'reason'='{}'
            AND e->>'id' ~ '^[A-Za-z0-9_-]{1,128}$'
            AND e->>'at' ~ '^([01][0-9]|2[0-3]):[0-5][0-9]$'
            AND e->>'outcome' IN ('missed','refused')
            AND jsonb_typeof(e->'reason')='string'
            AND length(btrim(e->>'reason')) BETWEEN 1 AND 500
            AND EXISTS(
                SELECT FROM (
                    SELECT v->>'type' AS kind,v->>'at' AS start_at,
                        lead(v->>'at') OVER (ORDER BY n) AS end_at
                    FROM jsonb_array_elements(r->'events') WITH ORDINALITY visit(v,n)
                    WHERE v->>'type' IN ('in','out')
                ) stay WHERE stay.kind='in' AND stay.start_at<=e->>'at'
                    AND (stay.end_at IS NULL OR stay.end_at>=e->>'at')
            )) IS TRUE ELSE false END
    FROM webos_childcare.centers(doc) c
    CROSS JOIN LATERAL jsonb_each(c.book->'collections') a
    CROSS JOIN LATERAL jsonb_array_elements(a.value) r
    CROSS JOIN LATERAL jsonb_array_elements(CASE WHEN jsonb_typeof(r->'pickupExceptions')='array'
        THEN r->'pickupExceptions' WHEN r?'pickupExceptions' THEN '[null]' ELSE '[]' END) e
    WHERE a.key LIKE 'attendance:%';
$$;

CREATE FUNCTION webos_childcare.capture_pickup_exceptions() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog SET jit=off AS $$
DECLARE doc jsonb;
BEGIN
    IF NEW.codec IS DISTINCT FROM 'childcare/1-json-1' THEN RETURN NEW; END IF;
    doc:=webos_childcare.read_fields(NEW.subject,NEW.id,NEW.ordinal);
    IF EXISTS(SELECT FROM webos_childcare.pickup_exception_events(doc) e
              GROUP BY e.center,e.decision HAVING count(*)>1 OR NOT bool_and(e.valid))
    THEN RAISE EXCEPTION 'Invalid missed or refused pickup record' USING ERRCODE='22023'; END IF;
    IF EXISTS(
        SELECT FROM webos_childcare.pickup_exception p WHERE (p.subject,p.item)=(NEW.subject,NEW.id)
        AND NOT EXISTS(SELECT FROM webos_childcare.pickup_exception_events(doc) e
            WHERE (e.center,e.decision,e.day,e.student,e.event_digest)=(p.center,p.decision,p.day,p.student,p.event_digest))
    ) THEN RAISE EXCEPTION 'An accepted pickup outcome cannot be edited or erased' USING ERRCODE='WF409'; END IF;
    INSERT INTO webos_childcare.pickup_exception
    SELECT NEW.subject,NEW.id,e.center,e.decision,e.day,e.student,NEW.ordinal,e.event_digest,
        CASE WHEN NEW.ordinal=1 THEN 'imported' ELSE 'recorded' END
    FROM webos_childcare.pickup_exception_events(doc) e
    ON CONFLICT(subject,item,center,decision) DO NOTHING;
    RETURN NEW;
END;
$$;

CREATE TRIGGER zz_childcare_pickup_exception AFTER INSERT ON webos_files.revision
    FOR EACH ROW WHEN (NEW.codec='childcare/1-json-1') EXECUTE FUNCTION webos_childcare.capture_pickup_exceptions();

CREATE OR REPLACE FUNCTION webos_childcare.pickup_history(who text,register_id uuid,current_edition bigint,attendance_day date)
RETURNS jsonb LANGUAGE sql SET search_path=pg_catalog SET jit=off AS $$
    WITH picked AS MATERIALIZED (
        SELECT p.subject,p.item,p.center,p.decision,p.day,p.student,p.revision,p.event_digest,p.source,true AS completed
        FROM webos_childcare.pickup_decision p
        WHERE (p.subject,p.item,p.day)=(who,register_id,attendance_day) AND p.revision<=current_edition
        UNION ALL
        SELECT p.subject,p.item,p.center,p.decision,p.day,p.student,p.revision,p.event_digest,p.source,false
        FROM webos_childcare.pickup_exception p
        WHERE (p.subject,p.item,p.day)=(who,register_id,attendance_day) AND p.revision<=current_edition
    ), editions AS MATERIALIZED (
        SELECT x.revision,webos_childcare.read_fields(who,register_id,x.revision) AS doc
        FROM (SELECT DISTINCT revision FROM picked) x
    ), results AS (
        SELECT p.*,coalesce(s.profile->>'name','Default register') AS center_name,
            webos_childcare.guardian_name(k) AS child,r.actor,coalesce(a.username,r.actor) AS recorder,
            coalesce(e.event->>'at',o.event->>'at') AS at_time,
            CASE WHEN p.completed THEN 'completed' ELSE e.event->>'outcome' END AS outcome,
            o.event->>'person' AS pickup,e.event->>'reason' AS reason
        FROM picked p JOIN editions old USING(revision)
        JOIN webos_files.revision r ON (r.subject,r.id,r.ordinal)=(p.subject,p.item,p.revision)
        LEFT JOIN webos_identity.account a ON a.subject=r.actor
        JOIN LATERAL webos_childcare.centers(old.doc) s ON s.center=p.center
        JOIN LATERAL jsonb_array_elements(s.book#>'{collections,students}') k ON k->>'id'=p.student
        LEFT JOIN LATERAL webos_childcare.pickup_exception_events(old.doc) e ON NOT p.completed
            AND (e.center,e.day,e.student,e.decision)=(p.center,p.day,p.student,p.decision)
        LEFT JOIN LATERAL (
            SELECT checkout.value AS event
            FROM jsonb_array_elements(s.book->'collections'->('attendance:'||to_char(p.day,'YYYY-MM-DD'))) pupil
            CROSS JOIN LATERAL jsonb_array_elements(pupil->'events') checkout(value)
            WHERE pupil->>'studentId'=p.student AND checkout.value->>'type'='out'
                AND encode(sha256(convert_to(checkout.value::text,'UTF8')),'hex')=p.event_digest
            LIMIT 1
        ) o ON p.completed
    )
    SELECT coalesce(jsonb_agg(jsonb_strip_nulls(jsonb_build_object('day',day,'center',center_name,
        'child',child,'outcome',outcome,'at',at_time,'pickup',pickup,'reason',reason,'recordedBy',recorder,
        'actor',actor,'revision',item::text||'.'||revision,'source',source))
        ORDER BY center_name,child,at_time,revision,decision),'[]')
    FROM results;
$$;

CREATE OR REPLACE VIEW webos_childcare.receipt_editions AS
SELECT subject,item,revision AS ordinal FROM webos_childcare.pickup_decision WHERE source='recorded'
UNION
SELECT subject,item,revision AS ordinal FROM webos_childcare.pickup_exception WHERE source='recorded';

ALTER FUNCTION webos_childcare.purge_unreferenced_editions(text,uuid,bigint[]) RENAME TO purge_completed_editions;

CREATE FUNCTION webos_childcare.purge_unreferenced_editions(who text,file_id uuid,protected bigint[])
RETURNS TABLE(ordinals bigint[],attachments text[],pending boolean)
LANGUAGE plpgsql SET search_path=pg_catalog SET jit=off AS $$
DECLARE kept bigint[];
BEGIN
    SELECT ARRAY(
        SELECT ordinal FROM unnest(protected) AS p(ordinal)
        UNION
        SELECT d.revision FROM webos_childcare.pickup_exception d
        WHERE (d.subject,d.item)=(who,file_id) AND
            (d.source='recorded' OR d.revision<=(SELECT max(ordinal) FROM unnest(protected) AS p(ordinal)))
    ) INTO kept;
    DELETE FROM webos_childcare.pickup_exception d
    WHERE (d.subject,d.item)=(who,file_id) AND d.source='imported' AND NOT d.revision=ANY(kept);
    RETURN QUERY SELECT * FROM webos_childcare.purge_completed_editions(who,file_id,kept);
END;
$$;

REVOKE ALL ON FUNCTION webos_childcare.pickup_exception_events(jsonb),
    webos_childcare.capture_pickup_exceptions(),webos_childcare.purge_unreferenced_editions(text,uuid,bigint[]) FROM PUBLIC;

COMMIT;
