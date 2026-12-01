"""Childcare commands reuse the signed WebOS Files authority."""

from datetime import date

from webos_storage.policy import Denied, exact, parts
from webos_storage.team_projects import dispatch_project


def dispatch(store, principal, request):
    if request.get('operation') != 'pickup-status':
        return dispatch_project(store, principal, request, app='childcare')
    exact(request, ('resource', 'operation', 'path', 'revision', 'day'))
    try:
        day = date.fromisoformat(request['day'])
        if day.isoformat() != request['day']:
            raise ValueError
    except (TypeError, ValueError) as error:
        raise Denied('Expected an attendance day') from error
    revision = request['revision']
    if not isinstance(revision, str) or not 1 <= len(revision) <= 128:
        raise Denied('Expected an accepted register revision')
    with store.tree(principal) as db:
        rows, = db.execute('SELECT webos_childcare.pickup_status(%s,%s,%s)', (list(parts(request['path'])), revision, day)).fetchone()
    return {'decisions': rows}
