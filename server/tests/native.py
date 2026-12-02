"""Childcare register replay through the non-owner WebOS Files database role."""
from contextlib import contextmanager
from copy import deepcopy
from hashlib import sha256
import base64
import json
import secrets
import time
from uuid import uuid4

import psycopg


def replay(database, starter, reference, *, catalog=False, retirement=False, migration=None):
    if retirement:
        expected_database, expected_count = (
            ('webos_qa_retired_asset_package01', 225) if migration else ('webos_qa_retired_childcare_package01', 226)
        )
        if database != expected_database:
            raise ValueError('Use the isolated Childcare retirement restore')
    elif not database.startswith('webos_qa_childcare'):
        raise ValueError('Use an isolated Childcare database')
    checks=[]
    with psycopg.connect(dbname=database) as db:
        sql=db.execute
        sql("SET LOCAL statement_timeout='65s'")
        if retirement:
            assert sql('SELECT count(*) FROM webos_release.migration').fetchone() == (expected_count,)
            if migration:
                sql('SET LOCAL ROLE webos_live_migrator')
                sql(migration)
                sql('RESET ROLE')
            sql("DELETE FROM webos_files.released_app WHERE app='childcare'")
        epochs=sql('SELECT t.epoch::text,a.epoch::text FROM webos_files.tree_authority t '
                   'CROSS JOIN webos_files.admission_authority a').fetchone()

        def check(label,result):
            assert result,label
            checks.append(label)

        projects={}
        current_subject=None

        def account(*previews):
            subject,sid='user:'+str(uuid4()),str(uuid4())
            x,y=(secrets.token_urlsafe(32) for _ in range(2))
            sql('INSERT INTO webos_identity.account(subject,username,password_hash,created) VALUES(%s,%s,%s,1)',
                (subject,'qachildcare'+uuid4().hex[:12],'unusable'))
            sql('INSERT INTO webos_identity.registered_session VALUES(%s,%s,%s,0,%s,%s,%s)',
                (secrets.token_urlsafe(32),sid,subject,int(time.time())+1600,x,y))
            sql('INSERT INTO webos_teams.enrolled VALUES(%s)',(subject,))
            for app in previews:
                sql('INSERT INTO webos_files.app_preview VALUES(%s,%s)',(app,subject))
            return subject,sid,x,y,*epochs

        @contextmanager
        def session(identity, ready=True):
            nonlocal current_subject
            current_subject=identity[0]
            with db.transaction():
                sql('SET LOCAL ROLE webos_live_files')
                assert sql('SELECT rolsuper,rolbypassrls FROM pg_roles WHERE rolname=current_user').fetchone()==(False,False)
                for key,value in zip(('subject','session','key_x','key_y','tree_epoch','admission_epoch'),identity,strict=True):
                    sql('SELECT set_config(%s,%s,true)',('webos_files.'+key,value))
                if ready and sql('SELECT webos_files.open_home()').fetchone()==('pending',):
                    sql("SELECT webos_files.finish_tree_home(ARRAY['Documents'])")
                yield
                sql('RESET ROLE')

        def ref(row):
            return f'{row[0]}.{row[1]}'

        def catalog_file(row):
            item, title, revision, digest, size = row[:5]
            assert revision.startswith(f'{item}.')
            projects[current_subject,title]=item
            return item,int(revision.split('.')[1]),digest,size,True

        def save(path,document,prior=None):
            body=json.dumps(document,ensure_ascii=False).encode()
            if catalog:
                return catalog_file(sql('SELECT * FROM webos_childcare.save_project(%s,%s,%s,%s)',
                                  (prior[0] if prior else uuid4(),path,ref(prior) if prior else None,body)).fetchone())
            return sql('SELECT * FROM webos_files.accept_transfer(%s,%s,%s,%s,%s)',
                       ([path],prior[2] if prior else None,body,sha256(body).hexdigest(),ref(prior) if prior else None)).fetchone()

        def opened(path,row):
            if catalog:
                binary=sql('SELECT * FROM webos_childcare.open_project(%s,%s)',(row[0],ref(row))).fetchone()[5]
            else:
                binary,=sql('SELECT webos_files.open_generated(%s,%s,%s)',([path],row[0],row[1])).fetchone()
            assert row[2]==sha256(binary).hexdigest() and row[3]==len(binary)
            return json.loads(binary)

        def reject(label,code,operation):
            try:
                with db.transaction():
                    operation()
            except psycopg.Error as error:
                assert error.sqlstate==code,(label,error.sqlstate,str(error))
            else:
                raise AssertionError(label)
            checks.append(label)

        manager=account('childcare')
        worker=account('childcare')
        ordinary=account()
        reviewer=account('childcare')
        outsider=account('childcare')
        path='Willow register.childcare'
        copy='Front desk copy.childcare'
        team=uuid4()
        lesson='attendance:2026-12-09'
        report=deepcopy(reference)
        student=report['collections']['students'][0]
        guardian=report['collections']['guardians'][0]
        slip=student['documents'][0]
        events=report['collections'][lesson][0]['events']
        events[1].update(pickupId='frontdesk-pickup',pickupGuardianId=guardian['id'])
        draft=deepcopy(report)
        draft['collections'][lesson][0]['events'].pop()

        def latest(name):
            if catalog:
                return catalog_file(sql('SELECT * FROM webos_childcare.open_project(%s,NULL)',
                                  (projects[current_subject,name],)).fetchone())
            return sql('SELECT * FROM webos_files.file_info(%s)',([name],)).fetchone()

        def decisions(name, row):
            if catalog:
                return sql('SELECT webos_childcare.project_pickup_status(%s,%s,%s::date)',
                           (row[0],ref(row),'2026-12-09')).fetchone()[0]
            return sql('SELECT webos_childcare.pickup_status(%s,%s,%s::date)',([name],ref(row),'2026-12-09')).fetchone()[0]

        def share(owner_row, recipient, access):
            if catalog:
                return sql("SELECT webos_teams.share_app_document('childcare',%s,%s,%s,%s,%s)",
                           (team,owner_row[0],ref(owner_row),recipient[0],access)).fetchone()[0]
            return sql("SELECT webos_teams.share_document('childcare',%s,%s,%s,%s,%s)",
                       (team,[path],ref(owner_row),recipient[0],access)).fetchone()[0]

        def take(project_id,name):
            if catalog:
                item,=sql("SELECT webos_teams.take_app_document('childcare',%s,%s,%s,%s)",
                          (team,project_id,name,uuid4())).fetchone()
                projects[current_subject,name]=item
            else:
                sql("SELECT webos_teams.take_document('childcare',%s,%s,%s,%s)",(team,project_id,name,uuid4()))
            return latest(name)

        def sources():
            query="SELECT project FROM webos_teams.documents('childcare') WHERE business=%s"
            if catalog:
                query="SELECT project FROM webos_teams.document_sources('childcare') WHERE business=%s AND catalog"
            return sql(query,(team,)).fetchall()

        with session(manager):
            first=save(path,starter)
            check('Starter import opens as a generated file under the Files runtime role',
                  first[4] and opened(path,first)==starter)
            original=save('Read the original reference.childcare',reference)
            check('A legacy reference with a known approved pickup reopens exactly',
                  opened('Read the original reference.childcare',original)==reference)
            check('Portable history shows the importer rather than asserting a new decision',
                  decisions('Read the original reference.childcare',original)[0]['source']=='imported')
            base=save(path,draft,first)
            check('Open attendance and the exact pickup slip round trip',opened(path,base)==draft)
            invalid=deepcopy(report)
            invalid['collections']['guardians'][0]['canPickup']=False
            reject('A file import cannot record an unapproved pickup','42501',lambda:save('Unapproved pickup.childcare',invalid))
            reject('A signed overwrite cannot record an unapproved pickup','42501',lambda:save(path,invalid,base))
            invalid=deepcopy(report)
            invalid['collections'][lesson][0]['events'][1]['pickupGuardianId']='outside-guardian'
            reject('A known display name supplies no pickup authority','42501',lambda:save(path,invalid,base))
            invalid=deepcopy(report)
            invalid['collections'][lesson][0]['events'][1]['at']='07:59'
            reject('A checkout cannot run before the matching check-in','22023',lambda:save(path,invalid,base))
            reject('Stale write preserves the current sign-in','WF409',lambda:save(path,starter,first))
            if catalog:
                check('Reports use the accepted saved register, and a new register has no pickup decisions',decisions(path,base)==[])
                check('Catalog lists the accepted project receipt',
                      any(row[2]==ref(base) for row in sql('SELECT * FROM webos_childcare.list_projects(NULL)').fetchall()))
                reject('A catalog save has no named Files entry','WF404',lambda:sql('SELECT webos_files.file_info(%s)',([path],)))
                reject('Catalog rejects a project from a different app','22023',
                       lambda:save('Wrong app',{'format':'wiki-backup','settings':{},'collections':{},'files':{}}))
            sql('SELECT webos_teams.create_business(%s,%s)',(team,'Willow fictional childcare'))
            sql('SELECT webos_teams.set_worker(%s,%s,true)',(team,worker[0]))
            share(base,worker,'edit')

        with session(worker):
            reject('Known manager register identity cannot open it directly','WF404' if catalog else 'WF409',lambda:opened(path,base))
            reject('Worker cannot look up pickup decisions by guessing the manager path and revision','WF404',lambda:decisions(path,base))
            [(project,)]=sources()
            taken=take(project,copy)
            check('An explicit grant provides a separate working copy',opened(copy,taken)==draft)

            def submit(info, owner_base=base):
                if catalog:
                    return sql("SELECT webos_teams.submit_app_document('childcare',%s,%s,%s,%s,%s)",
                               (team,project,info[0],ref(info),ref(owner_base))).fetchone()[0]
                return sql("SELECT webos_teams.submit_document('childcare',%s,%s,%s,%s,%s)",
                           (team,project,[copy],ref(info),ref(owner_base))).fetchone()[0]

            unauthorized=deepcopy(draft)
            unauthorized['collections']['guardians'].append(dict(guardian,id='unapproved-alternate',firstName='Alternate'))
            worker_edit=save(copy,unauthorized,taken)
            reject('Worker cannot create a pickup authorization in the shared register','42501',lambda:submit(worker_edit))
            finished=save(copy,report,worker_edit)
            accepted=submit(finished)
            check('Worker can submit a pickup approved by the manager',accepted!=ref(base))
            if catalog:
                check('Retrying the worker decision returns the same accepted revision',submit(finished)==accepted)
            worker_report=opened(copy,finished)
            check('Working copy preserved the authorized person and correction reason',worker_report==report)

        with session(manager):
            done=latest(path)
            check('Manager reopens the same accepted pickup and signed evidence',opened(path,done)==report)
            proof=decisions(path,done)
            check('The saved register exposes the signed worker and exact accepted decision',len(proof)==1
                  and proof[0]['source']=='recorded' and proof[0]['actor']==worker[0]
                  and proof[0]['revision']==ref(done) and proof[0]['pickup']=='Rowan Elm' and proof[0]['child']=='Robin Elm')
            reject('A stale open cannot read decisions as a newer register','WF409',lambda:decisions(path,base))
            invalid=deepcopy(report)
            invalid['collections'][lesson][0]['events'][1]['at']='16:31'
            reject('An accepted pickup decision is immutable','WF409',lambda:save(path,invalid,done))
            reject('An accepted checkout cannot be removed by restoring the draft','WF409',lambda:save(path,draft,done))
            invalid=deepcopy(report)
            invalid['files'][slip['path']]=base64.b64encode(b'x'*slip['size']).decode()
            reject('A reference path cannot replace the original signed slip','WF409',lambda:save(path,invalid,done))
            sql('SELECT webos_teams.set_worker(%s,%s,false)',(team,worker[0]))
            revoked=deepcopy(report)
            revoked['collections']['guardians'][0]['canPickup']=False
            revoked['center']={'id':'renamed-center','name':'Renamed Willow','zone':'Europe/London'}
            new=save(path,revoked,done)
            check('Revocation leaves the historical pickup visible with its original person',opened(path,new)==revoked)
            check('The pickup receipt keeps the center label from the decision edition',decisions(path,new)==proof)
            portable=save('After revocation export.childcare',revoked)
            check('The owner can reimport the exact history after revocation',opened('After revocation export.childcare',portable)==revoked
                  and decisions('After revocation export.childcare',portable)[0]['source']=='imported')
            altered=deepcopy(revoked)
            altered['collections'][lesson][0]['events'][-1]['at']='16:31'
            reject('An import cannot invent altered pickup history after revocation','42501',lambda:save('Altered history.childcare',altered))
            sql('SELECT webos_teams.set_worker(%s,%s,true)',(team,reviewer[0]))
            share(new,reviewer,'read')
            invalid=deepcopy(revoked)
            invalid['collections'][lesson][0]['events'].extend([{'type':'in','at':'16:40'},
                {'type':'out','at':'17:00','person':events[1]['person'],'pickupId':'after-revocation','pickupGuardianId':guardian['id']}])
            reject('Current revocation prevents a later checkout for the same person','42501',lambda:save(path,invalid,new))
            reject('Files runtime cannot query the raw Childcare tables','42501',lambda:sql('SELECT * FROM webos_childcare.pickup_decision'))
            if catalog:
                reject('Files runtime cannot bypass current project authorization on pickup history','42501',lambda:sql(
                       'SELECT webos_childcare.pickup_history(%s,%s,%s,%s::date)',(manager[0],new[0],new[1],'2026-12-09')))
            london=deepcopy(starter)
            london['center']={'id':'london','name':'London fixture','zone':'Europe/London'}
            london['settings']['currency']='GBP'
            london['collections']['plans']=[dict(id='careplan',name='Weekly',amountCents=7955)]
            tokyo={key:deepcopy(london[key]) for key in ('format','settings','collections','files')}
            tokyo['settings']['currency']='JPY'
            tokyo['collections']['plans'][0]['amountCents']=800000
            london['centers']=[dict(center={'id':'tokyo','name':'Tokyo fixture','zone':'Asia/Tokyo'},document=tokyo)]
            other='Two childcare centers.childcare'
            region=save(other,london)
            check('Independent London and Tokyo settings and amounts reconstruct',opened(other,region)==london)
            wrong=deepcopy(london)
            wrong['centers'][0]['document']['collections']['plans'][0]['amountCents']+=1
            reject('A fractional yen is refused','22023',lambda:save(other,wrong,region))

        with session(worker):
            check('Revoked worker keeps the delivered copy and sees no active project',
                  opened(copy,finished)==report and not sources())
            reject('A removed worker cannot submit again','42501',lambda:submit(finished,new))
        with session(ordinary):
            reject('An ordinary account cannot import a protected register','42501',lambda:save('Unenrolled.childcare',starter))
            if catalog:
                reject('An ordinary account cannot access catalog pickup history','42501',lambda:decisions(path,done))
        with session(outsider):
            reject('An unrelated enrolled account cannot borrow accepted history','42501',lambda:save('Outside history.childcare',revoked))
        with session(reviewer):
            past='Read-only archived pickup.childcare'
            accepted_copy=take(project,past)
            check('A current read grant can open an exact copy of revoked historical approval',
                  opened(past,accepted_copy)==revoked and decisions(past,accepted_copy)[0]['source']=='imported')

        check('The database registers the signed worker on the accepted childcare revision',sql(
            'SELECT p.student,p.guardian,p.source,r.actor FROM webos_childcare.pickup_decision p '
            'JOIN webos_files.revision r ON (r.subject,r.id,r.ordinal)=(p.subject,p.item,p.revision) '
            'WHERE (p.subject,p.item)=(%s,%s)',(manager[0],done[0])).fetchall()==[(student['id'],guardian['id'],'recorded',worker[0])])
        check('The original uploaded slip is present byte for byte',sql(
            'SELECT c.bytes FROM webos_childcare.attachment a JOIN webos_files.content c ON c.digest=a.digest '
            'WHERE (a.subject,a.item,a.center,a.path)=(%s,%s,%s,%s)',
            (manager[0],done[0],'@primary',slip['path'])).fetchone()==(base64.b64decode(reference['files'][slip['path']]),))
        check('Administrative revisions store no serialized register copies',sql(
            "SELECT count(*) FROM webos_files.revision r JOIN webos_files.content c USING(digest) WHERE r.subject=%s AND r.codec='childcare/1-json-1'",
            (manager[0],)).fetchone()==(0,))
        if retirement:
            def one(query, *params):
                return sql(query,params).fetchone()[0]

            def purge():
                with db.transaction():
                    sql('SET LOCAL ROLE webos_live_renewal')
                    assert sql('SELECT rolsuper,rolbypassrls FROM pg_roles WHERE rolname=current_user').fetchone()==(False,False)
                    result=one('SELECT webos_credit.purge_retired_files(%s)',manager[0])
                    sql('RESET ROLE')
                    return result

            def revisions(row):
                return [entry[0] for entry in sql('SELECT ordinal FROM webos_files.revision '
                    'WHERE (subject,id)=(%s,%s) ORDER BY ordinal',(manager[0],row[0]))]

            # The negative preview checks above ran with the release temporarily
            # removed. Exercise cleanup and archive access under the live policy.
            sql("INSERT INTO webos_files.released_app VALUES('childcare')")
            for account_fixture in (manager, worker, reviewer, outsider):
                sql("DELETE FROM webos_files.app_preview WHERE app='childcare' AND subject=%s",(account_fixture[0],))
            private=deepcopy(revoked)
            private['center']['name']='Private register notes'
            extra_data=('Private Childcare draft '+uuid4().hex).encode()
            extra_id=uuid4().hex[:17]
            extra=dict(slip,id=extra_id,name='Private draft.txt',size=len(extra_data),
                       path=f"students/{student['id']}/{extra_id}-Private draft.txt")
            private['collections']['students'][0]['documents'].append(extra)
            private['files'][extra['path']]=base64.b64encode(extra_data).decode()
            final=deepcopy(revoked)
            final['center']['name']='Willow front desk'
            closed_name='Closed private register.childcare'
            portable_name='After revocation export.childcare'
            with session(manager):
                fifth=save(path,private,new)
                private['center']['name']='Revised private register notes'
                sixth=save(path,private,fifth)
                seventh=save(path,final,sixth)
                imported_final=save(portable_name,final,portable)
                imported_proof=decisions(portable_name,imported_final)
                closed_base=save(closed_name,draft)
                closed=save(closed_name,report,closed_base)
                closed_proof=decisions(closed_name,closed)
                closed_final=save(closed_name,revoked,closed)
                assert closed_final[1]==3 and closed_proof[0]['source']=='recorded'
                reject('Files cannot run the private register deleter','42501',lambda:one(
                    'SELECT webos_childcare.purge_private_project(%s,%s)',manager[0],closed[0]))
            reject('Renewal cannot purge the active manager’s registers','42501',purge)

            # Synthetic addressed reference and closure keep the fixture focused
            # on how cleanup handles both imported and recorded pickup history.
            one('SELECT webos_exchange.reference(%s,%s,%s)',manager[0],*imported_final[:2])
            listing='app_project' if catalog else 'location'
            sql(f'DELETE FROM webos_files.{listing} WHERE (subject,id)=(%s,%s)',(manager[0],closed[0]))
            assert not one('SELECT EXISTS (SELECT FROM webos_teams.project WHERE (owner_subject,item)=(%s,%s))',
                           manager[0],closed[0])
            charge=str(uuid4())
            one('SELECT webos_credit.finish_signup(%s)',manager[0])
            one("SELECT webos_ledger.reserve_charge(%s,%s,9801,'Synthetic prior charge')",charge,manager[0])
            one("SELECT webos_ledger.finish_charge(%s,%s,'posted')",charge,manager[0])
            due=one('UPDATE webos_credit.account_lifetime SET paid_through='
                    'floor(extract(epoch FROM clock_timestamp()))-60 WHERE subject=%s RETURNING paid_through',manager[0])
            with db.transaction():
                sql('SET LOCAL ROLE webos_live_renewal')
                assert one('SELECT webos_credit.process_due(%s,%s)',manager[0],due)=='retiring'
                assert one('SELECT webos_credit.process_due(%s,%s)',manager[0],due)=='skipped'
                sql('RESET ROLE')
            swept=purge()
            assert (swept['removed'],swept['content'],swept['preserved'],swept['deferred'])==(2,1,3,0),swept
            sql('SET CONSTRAINTS ALL IMMEDIATE')
            sql('SET CONSTRAINTS ALL DEFERRED')
            check('Private imported and regional registers are removed with their normalized facts',
                  revisions(original)==[] and revisions(region)==[] and not one(
                      'SELECT EXISTS (SELECT FROM webos_childcare.field_fact WHERE subject=%s AND item IN (%s,%s))',
                      manager[0],original[0],region[0]))
            check('Archived register retains only the signed, referenced and archived editions',
                  revisions(seventh)==[base[1],done[1],new[1],seventh[1]])
            check('Receipt survives closure of the private listing without a team binding',revisions(closed)==[closed[1]])
            check('The addressed copy keeps the original imported pickup decision as well as the addressed edition',
                  revisions(portable)==[portable[1],imported_final[1]])
            for row in (base,done,new,seventh,closed,portable,imported_final):
                binary=one('SELECT webos_files.revision_bytes(%s,%s,%s)',manager[0],*row[:2])
                assert (sha256(binary).hexdigest(),len(binary))==row[2:4],row
            checks.append('Each retained register reconstructs its exact accepted digest and length')
            for row, expected_proof in ((done,proof),(seventh,proof),(closed,closed_proof),(imported_final,imported_proof)):
                assert one('SELECT webos_childcare.pickup_history(%s,%s,%s,%s::date)',
                           manager[0],*row[:2],'2026-12-09')==expected_proof
            checks.append('Historical pickup proofs retain the original name, actor and decision edition')
            original_data=base64.b64decode(reference['files'][slip['path']])
            check('Unused attachment bytes are collected and the original signed pickup slip remains',
                  not one('SELECT EXISTS (SELECT FROM webos_files.content WHERE digest=%s)',sha256(extra_data).hexdigest())
                  and one('SELECT bytes FROM webos_files.content WHERE digest=%s',sha256(original_data).hexdigest())==original_data)
            check('Repeated cleanup preserves the same evidence without deleting anything else',
                  purge()==dict(removed=0,directories=0,content=0,preserved=swept['preserved'],deferred=0))
            with session(manager,ready=False):
                reject('The retired manager cannot reopen with the prior session','42501',
                       lambda:one('SELECT webos_files.open_home()'))
            with session(reviewer):
                recovered='Shared register after retirement.childcare'
                recovery=take(project,recovered)
                check('A current grantee reopens the archived checksum and original pickup document',
                      recovery[2]==seventh[2] and opened(recovered,recovery)==final
                      and decisions(recovered,recovery)[0]['source']=='imported' and opened(past,accepted_copy)==revoked)
            for ungranted in (worker,outsider):
                with session(ungranted):
                    reject('A former worker or unrelated account cannot take the archive','42501',
                           lambda:take(project,'Unauthorized recovery.childcare'))
            sql('SET CONSTRAINTS ALL IMMEDIATE')
        db.rollback()
    return {'count':len(checks),'checks':checks}
