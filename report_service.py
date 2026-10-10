"""Bounded local report snapshots for optional AI refinement of the same draft."""
from copy import deepcopy
import threading
import time
import uuid

from errors import UserError

REPORT_TTL_SECONDS = 900
MAX_REPORTS = 20
_reports = {}
_lock = threading.Lock()


def remember(report, namespace):
    report_id = uuid.uuid4().hex
    current = time.monotonic()
    with _lock:
        for key in list(_reports):
            if current - _reports[key][0] >= REPORT_TTL_SECONDS:
                del _reports[key]
        while len(_reports) >= MAX_REPORTS:
            del _reports[next(iter(_reports))]
        _reports[report_id] = (current, str(namespace), deepcopy(report))
    return {**report, 'report_id': report_id}


def recall(report_id, namespace):
    with _lock:
        stored = _reports.get(report_id)
        if not stored or stored[1] != str(namespace) or time.monotonic() - stored[0] >= REPORT_TTL_SECONDS:
            raise UserError('本地草稿已过期，请重新生成报表后再整理标题')
        return {**deepcopy(stored[2]), 'report_id': report_id}
