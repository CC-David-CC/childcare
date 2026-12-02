BEGIN;

-- A recorded pickup is a durable decision. An imported copy is evidence of
-- import and remains needed only when a surviving edition uses its history.
CREATE VIEW webos_childcare.receipt_editions AS
SELECT DISTINCT subject,item,revision AS ordinal FROM webos_childcare.pickup_decision WHERE source='recorded';
REVOKE ALL ON webos_childcare.receipt_editions FROM PUBLIC;

CREATE FUNCTION webos_childcare.purge_unreferenced_editions(who text, file_id uuid, protected bigint[])
RETURNS TABLE(ordinals bigint[], attachments text[], pending boolean)
LANGUAGE plpgsql SET search_path=pg_catalog SET jit=off AS $$
DECLARE latest_protected bigint; kept bigint[];
BEGIN
    SELECT max(ordinal) INTO latest_protected FROM unnest(protected) AS k(ordinal);
    SELECT ARRAY(
        SELECT ordinal FROM unnest(protected) AS k(ordinal)
        UNION
        SELECT d.revision FROM webos_childcare.pickup_decision d
        WHERE (d.subject,d.item)=(who,file_id) AND (d.source='recorded' OR d.revision<=latest_protected)
    ) INTO kept;
    SELECT array_agg(r.ordinal ORDER BY r.ordinal) INTO ordinals FROM webos_files.revision r
    WHERE (r.subject,r.id)=(who,file_id) AND NOT r.ordinal=ANY(kept);
    pending:=false;
    IF ordinals IS NULL THEN RETURN NEXT; RETURN; END IF;

    DELETE FROM webos_childcare.pickup_decision d
    WHERE (d.subject,d.item)=(who,file_id) AND d.source='imported' AND d.revision=ANY(ordinals);

    -- Round both ends of each half-open period up to the next retained
    -- ordinal. Delete empty periods first so an obsolete current value cannot
    -- collide with an earlier value that becomes current after pruning.
    WITH bounds AS MATERIALIZED (
        SELECT r.ordinal,min(r.ordinal) FILTER (WHERE r.ordinal=ANY(kept))
            OVER (ORDER BY r.ordinal ROWS BETWEEN CURRENT ROW AND UNBOUNDED FOLLOWING) AS boundary
        FROM webos_files.revision r WHERE (r.subject,r.id)=(who,file_id)
    ), empty_fields AS (
        SELECT f.path,f.since FROM webos_childcare.field_fact f
        JOIN bounds lo ON lo.ordinal=f.since LEFT JOIN bounds hi ON hi.ordinal=f.until
        WHERE (f.subject,f.item)=(who,file_id) AND (lo.boundary IS NULL OR lo.boundary=hi.boundary)
    ), deleted AS (
        DELETE FROM webos_childcare.field_fact f USING empty_fields e
        WHERE (f.subject,f.item,f.path,f.since)=(who,file_id,e.path,e.since)
    ), empty_attachments AS (
        SELECT p.center,p.path,p.since FROM webos_childcare.attachment_period p
        JOIN bounds lo ON lo.ordinal=p.since LEFT JOIN bounds hi ON hi.ordinal=p.until
        WHERE (p.subject,p.item)=(who,file_id) AND (lo.boundary IS NULL OR lo.boundary=hi.boundary)
    )
    DELETE FROM webos_childcare.attachment_period p USING empty_attachments e
    WHERE (p.subject,p.item,p.center,p.path,p.since)=(who,file_id,e.center,e.path,e.since);

    WITH bounds AS MATERIALIZED (
        SELECT r.ordinal,min(r.ordinal) FILTER (WHERE r.ordinal=ANY(kept))
            OVER (ORDER BY r.ordinal ROWS BETWEEN CURRENT ROW AND UNBOUNDED FOLLOWING) AS boundary
        FROM webos_files.revision r WHERE (r.subject,r.id)=(who,file_id)
    ), field_moves AS (
        SELECT f.path,f.since,lo.boundary AS start_at,hi.boundary AS end_at FROM webos_childcare.field_fact f
        JOIN bounds lo ON lo.ordinal=f.since LEFT JOIN bounds hi ON hi.ordinal=f.until
        WHERE (f.subject,f.item)=(who,file_id) AND (f.since,f.until) IS DISTINCT FROM (lo.boundary,hi.boundary)
    ), moved AS (
        UPDATE webos_childcare.field_fact f SET since=m.start_at,until=m.end_at FROM field_moves m
        WHERE (f.subject,f.item,f.path,f.since)=(who,file_id,m.path,m.since)
    ), attachment_moves AS (
        SELECT p.center,p.path,p.since,lo.boundary AS start_at,hi.boundary AS end_at FROM webos_childcare.attachment_period p
        JOIN bounds lo ON lo.ordinal=p.since LEFT JOIN bounds hi ON hi.ordinal=p.until
        WHERE (p.subject,p.item)=(who,file_id) AND (p.since,p.until) IS DISTINCT FROM (lo.boundary,hi.boundary)
    )
    UPDATE webos_childcare.attachment_period p SET since=m.start_at,until=m.end_at FROM attachment_moves m
    WHERE (p.subject,p.item,p.center,p.path,p.since)=(who,file_id,m.center,m.path,m.since);

    WITH unused AS (
        DELETE FROM webos_childcare.attachment a WHERE (a.subject,a.item)=(who,file_id)
          AND NOT EXISTS(SELECT FROM webos_childcare.attachment_period p
                         WHERE (p.subject,p.item,p.center,p.path)=(a.subject,a.item,a.center,a.path))
        RETURNING a.digest
    )
    SELECT array_agg(DISTINCT digest) INTO attachments FROM unused;
    RETURN NEXT;
END;
$$;

CREATE FUNCTION webos_childcare.purge_private_project(who text, file_id uuid) RETURNS text[]
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
BEGIN
    IF EXISTS(SELECT FROM webos_childcare.receipt_editions d WHERE (d.subject,d.item)=(who,file_id)) THEN
        RAISE EXCEPTION 'Recorded pickup history must be retained' USING ERRCODE='23503';
    END IF;
    RETURN (SELECT result.attachments FROM webos_childcare.purge_unreferenced_editions(who,file_id,'{}') result);
END;
$$;

REVOKE ALL ON FUNCTION webos_childcare.purge_private_project(text,uuid),
    webos_childcare.purge_unreferenced_editions(text,uuid,bigint[]) FROM PUBLIC;
INSERT INTO webos_files.private_project_cleanup(app,function_schema,function_name,edition_function,receipt_editions)
VALUES('childcare','webos_childcare','purge_private_project','purge_unreferenced_editions','webos_childcare.receipt_editions');

COMMIT;
