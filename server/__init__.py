"""Childcare commands reuse the signed WebOS Files authority."""
import base64
from datetime import date
import re
from uuid import UUID

from webos_storage.policy import Denied, exact, parts
from webos_storage.team_projects import TEAM_CATALOG_FIELDS, TEAM_FIELDS, dispatch_project

MAX_PROJECT_BYTES = 128 * 1024 * 1024
PROJECT_FIELDS = {
    'project-list': ('after',),
    'project-open': ('project', 'expectedRevision'),
    'project-save': ('project', 'title', 'expectedRevision', 'data'),
}


def identifier(value):
    if isinstance(value, str):
        try:
            if str(UUID(value)) == value:
                return value
        except ValueError:
            pass
    raise Denied('Expected a WebOS project identifier')


def accepted_revision(project, revision):
    if not isinstance(revision, str) or not re.fullmatch(re.escape(project) + r'\.[1-9][0-9]{0,18}', revision):
        raise Denied('Expected an accepted register revision')
    return revision


def receipt(row):
    item, title, revision, digest, size = row[:5]
    return {'id': str(item), 'title': title, 'acceptedRevision': revision, 'sha256': digest, 'bytes': size}


def catalog_request(store, principal, request):
    operation = request['operation']
    exact(request, ('resource', 'operation', *PROJECT_FIELDS[operation]))
    if operation == 'project-list':
        after = request['after']
        with store.tree(principal) as db:
            rows = db.execute('SELECT * FROM webos_childcare.list_projects(%s)',
                              (None if after is None else identifier(after),)).fetchall()
        return {'projects': [receipt(row) for row in rows[:64]], 'next': str(rows[63][0]) if len(rows) > 64 else None}

    project = identifier(request['project'])
    expected = request['expectedRevision']
    if expected is not None:
        accepted_revision(project, expected)
    if operation == 'project-open':
        with store.tree(principal) as db:
            row = db.execute('SELECT * FROM webos_childcare.open_project(%s,%s)', (project, expected)).fetchone()
        return {**receipt(row), 'data': base64.b64encode(row[5]).decode('ascii')}

    title, encoded = request['title'], request['data']
    if not isinstance(title, str) or title != title.strip() or not 1 <= len(title) <= 120:
        raise Denied('Expected a Childcare project name')
    if not isinstance(encoded, str) or not 0 < len(encoded) <= 4 * ((MAX_PROJECT_BYTES + 2) // 3):
        raise Denied('Expected a bounded Childcare project')
    try:
        data = base64.b64decode(encoded, validate=True)
    except ValueError:
        raise Denied('Invalid Childcare project encoding') from None
    with store.mutation(principal) as db:
        row = db.execute('SELECT * FROM webos_childcare.save_project(%s,%s,%s,%s)', (project, title, expected, data)).fetchone()
    return receipt(row)


def pickup_status(store, principal, request):
    selector = 'project' if 'project' in request else 'path'
    exact(request, ('resource', 'operation', selector, 'revision', 'day'))
    try:
        day = date.fromisoformat(request['day'])
        if day.isoformat() != request['day']:
            raise ValueError
    except (TypeError, ValueError) as error:
        raise Denied('Expected an attendance day') from error
    revision = request['revision']
    if selector == 'project':
        project = identifier(request['project'])
        query = 'SELECT webos_childcare.project_pickup_status(%s,%s,%s)'
        arguments = (project, accepted_revision(project, revision), day)
    else:
        if not isinstance(revision, str) or not 1 <= len(revision) <= 128:
            raise Denied('Expected an accepted register revision')
        query = 'SELECT webos_childcare.pickup_status(%s,%s,%s)'
        arguments = (list(parts(request['path'])), revision, day)
    with store.tree(principal) as db:
        rows, = db.execute(query, arguments).fetchone()
    return {'decisions': rows}


def dispatch(store, principal, request):
    if request.get('resource') != 'childcare' or not isinstance(operation := request.get('operation'), str):
        raise Denied('Expected a Childcare command')
    if operation == 'pickup-status':
        return pickup_status(store, principal, request)
    if operation in PROJECT_FIELDS:
        return catalog_request(store, principal, request)
    if operation in TEAM_FIELDS or operation in TEAM_CATALOG_FIELDS:
        return dispatch_project(store, principal, request, app='childcare', catalog_projects=True)
    raise Denied('Unknown Childcare command')
