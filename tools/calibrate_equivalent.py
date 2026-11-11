#!/usr/bin/env python3
"""用你自己的参考数据（某个统计平台的单日当量）标定 Equivalent.model 的系数。

先导出特征：WORKBENCH_DATA_DIR=<数据副本> build/wbctl features 2026-09-01 2026-09-18 > a.json
参考数据存成 JSON：{"2026-09-01": 224, ...}
再运行：python3 tools/calibrate_equivalent.py reference.json a.json b.json ...
需要 numpy、scipy。打包的应用不依赖这个脚本。
"""
import collections, json, sys
import numpy as np
from scipy.optimize import nnls

COLS = ['script', 'markup', 'test', 'day']

commits = []
PLATFORM = json.load(open(sys.argv[1]))
for path in sys.argv[2:]:
    commits += json.load(open(path))['commits']
commits = [c for c in commits if c['day'] in PLATFORM]
# Swift 端按提交时间排序；导出里没有时间，按文件顺序（已排好）
def table(sat):
    t = collections.defaultdict(lambda: collections.defaultdict(float)); seen = set()
    for c in commits:
        t[c['day']]['day'] = 1
        if c['merge']: continue
        for f in c['files']:
            if f['key']:
                if f['key'] in seen: continue
                seen.add(f['key'])
            tot = f['script'] + f['markup']
            if not tot: continue
            k = 1 / (1 + tot / sat)
            if f['category'] in ('business', 'tool'):
                t[c['day']]['script'] += f['script'] * k; t[c['day']]['markup'] += f['markup'] * k
            elif f['category'] == 'test':
                t[c['day']]['test'] += tot * k
    return t

days = sorted(PLATFORM); y = np.array([PLATFORM[d] for d in days], float)
w = 1 / np.maximum(y, 50)
def fit(A, y, w): return nnls(A * w[:, None], y * w)[0]
best = None
for sat in [1000, 2000, 3000, 4000, 6000, 8000, 1e9]:
    t = table(sat); A = np.array([[t[d][c] for c in COLS] for d in days])
    co = fit(A, y, w)
    loo = np.array([A[i] @ fit(A[np.arange(len(y)) != i], y[np.arange(len(y)) != i], w[np.arange(len(y)) != i]) for i in range(len(y))])
    err = np.abs(loo - y) / np.maximum(y, 50)
    pred = A @ co
    row = (err.mean(), sat, co, pred, loo, err)
    print(f"sat={sat:>10.0f} 留一平均 {err.mean():.1%} 中位 {np.median(err):.1%}  " + ' '.join(f'{c}={v:.3f}' for c, v in zip(COLS, co)))
    if best is None or row[0] < best[0]: best = row
_, sat, co, pred, loo, err = best
print(f"\n最佳 saturation={sat:.0f}: " + ', '.join(f'{c}: {v:.3f}' for c, v in zip(COLS, co)))
for i, d in enumerate(days):
    print(f"  {d} 参考 {int(y[i]):>5} 估算 {round(pred[i]):>5} 留一 {round(loo[i]):>5} {(pred[i]-y[i])/max(y[i],50):+.0%}")
