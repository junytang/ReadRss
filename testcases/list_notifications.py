#!/usr/bin/env python3
"""Architecture guard for the article list's LazyForEach notification discipline.

The "screen blinks while scrolling" regression class comes from
ArticleListView's hot paths calling the heavy full-list notification
(dataSource.replace -> onDataReloaded) where a targeted one is required:

  - finger release -> markScrolledArticles swaps out-of-viewport unread rows
    -> readStatusTick -> onReadStatusChanged: a replace() here re-keyed and
    re-anchored the whole list (visible blink). Must notifyKeysChanged().
  - onReachEnd -> loadMore / expandToFullPage chunks -> fetchAppend: a
    replace() here re-anchored the list mid-fling. Must notifyAppended().
  - markScrolledArticles itself must publish exactly ONE tick for the whole
    batch (silent markRead + one notifyChanged), never a per-row tick.

The Hypium suite covers ArticleDataSource's own semantics; a @Component
struct cannot be instantiated under Hypium, so this script guards the WIRING
inside ArticleListView by scanning the source. Run: python3 list_notifications.py
"""
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ALV_PATH = os.path.join(ROOT, 'harmony', 'entry', 'src', 'main', 'ets',
                        'components', 'ArticleListView.ets')
ADS_PATH = os.path.join(ROOT, 'harmony', 'entry', 'src', 'main', 'ets',
                        'components', 'ArticleDataSource.ets')
FLV_PATH = os.path.join(ROOT, 'harmony', 'entry', 'src', 'main', 'ets',
                        'components', 'FeedListView.ets')

FAILURES = []


def fail(msg):
    FAILURES.append(msg)


def read(path):
    with open(path, encoding='utf-8') as f:
        return f.read()


def strip_comments(src):
    src = re.sub(r'/\*.*?\*/', '', src, flags=re.S)
    # [^:] guards 'https://' style URLs inside strings.
    return re.sub(r'(^|[^:])//[^\n]*', '', src)


def method_body(src, name):
    """Return the comment-stripped brace-balanced body of the DEFINITION of
    `name(...)`. Call sites and doc-comment mentions are skipped by requiring
    the parameter list to be followed by an optional return type and an
    opening brace. Raises if the definition is missing so a rename cannot
    silently void the guard."""
    pos = 0
    while True:
        start = src.find(name + '(', pos)
        if start < 0:
            raise AssertionError('method not found: %s' % name)
        pos = start + 1
        close = src.find(')', start)
        if close < 0:
            continue
        after = src[close + 1:close + 80]
        if not re.match(r'\s*(\:\s*[A-Za-z0-9_<>\[\], ]*\s*)?\{', after):
            continue  # call site (`this.name(x);`) or doc mention
        brace = src.find('{', close)
        if brace < 0:
            continue
        depth = 0
        for i in range(brace, len(src)):
            if src[i] == '{':
                depth += 1
            elif src[i] == '}':
                depth -= 1
                if depth == 0:
                    return strip_comments(src[brace:i + 1])
        raise AssertionError('unbalanced braces in: %s' % name)


def require(body, needle, where, why):
    if needle not in body:
        fail('%s must call %s — %s' % (where, needle, why))


def forbid(body, needle, where, why):
    if needle in body:
        fail('%s must NOT call %s — %s' % (where, needle, why))


def main():
    alv = read(ALV_PATH)
    ads = read(ADS_PATH)

    # --- ArticleListView wiring (the struct Hypium cannot instantiate) ---
    where = 'ArticleListView.onReadStatusChanged'
    body = method_body(alv, 'onReadStatusChanged')
    require(body, 'notifyKeysChanged(', where,
            'the optimistic-mark tick must notify only key-changed rows')
    forbid(body, '.replace(', where,
           'a full onDataReloaded here re-keyed and re-anchored the list '
           '(the blink when unread rows scrolled out on finger release)')
    forbid(body, 'setArticles(', where, 'same as .replace( — full reload')

    where = 'ArticleListView.fetchAppend'
    body = method_body(alv, 'fetchAppend')
    require(body, 'notifyAppended(', where,
            'a tail append must fire per-index onDataAdd for the new rows')
    forbid(body, 'setArticles(', where,
           'a full reload here re-anchored the list mid-fling (blink on '
           'loadMore / expand chunks during scrolling)')
    forbid(body, '.replace(', where, 'same as setArticles( — full reload')

    where = 'ArticleListView.markScrolledArticles'
    body = method_body(alv, 'markScrolledArticles')
    forbid(body, 'setArticles(', where, 'scroll marking must not reload the list')
    forbid(body, '.replace(', where, 'scroll marking must not reload the list')
    if body.count('notifyChanged(') != 1:
        fail('%s must publish exactly ONE notifyChanged() for the whole '
             'batch (silent markRead + single tick); found %d'
             % (where, body.count('notifyChanged(')))

    require(alv, '.cachedCount(', 'ArticleListView',
            'LazyForEach without an explicit cache window flashes blank rows '
            'on fast flings')
    require(alv, 'articleRowKey(', 'ArticleListView',
            'the LazyForEach keyGenerator must be articleRowKey '
            '(id+isRead+isStarred) — an id-only key breaks optimistic marks')

    # --- Drawer banner counts: published PER FILTER, must follow switches ---
    where = 'ArticleListView.reloadForFilterSwitch'
    body = method_body(alv, 'reloadForFilterSwitch')
    require(body, 'applyCountsDelta(', where,
            'the drawer banner count depends on the NEW filter '
            '(drawerTotalCount); a filter switch that skips the re-publish '
            'leaves the drawer banner showing the previous filter\'s count '
            '(regression of the filter-switch fast path)')

    where = 'ArticleListView.load'
    body = method_body(alv, 'load')
    require(body, 'refreshCounts(', where,
            'the full load path must re-read the DB count baselines — they '
            'feed applyCountsDelta, which publishes the drawer banner count')

    # --- ArticleDataSource: heavy notification only from replace() ---
    where = 'ArticleDataSource.replace'
    body = method_body(ads, 'replace')
    require(body, 'onDataReloaded', where,
            'replace() is the full-reload path and must fire onDataReloaded')

    where = 'ArticleDataSource.notifyAppended'
    body = method_body(ads, 'notifyAppended')
    forbid(body, 'onDataReloaded', where,
           'tail appends must never fire the heavy full reload')
    require(body, 'onDataAdd(', where,
            'tail appends must fire per-index onDataAdd')

    where = 'ArticleDataSource.notifyKeysChanged'
    body = method_body(ads, 'notifyKeysChanged')
    forbid(body, 'onDataReloaded', where,
           'key diffs must never fire the heavy full reload')
    require(body, 'onDataChange(', where,
            'key diffs must fire per-index onDataChange')

    # --- FeedListView drawer rows: pure-function projection (review fix 1.6) ---
    flv = read(FLV_PATH)
    where = 'FeedListView.listRows'
    body = method_body(flv, 'listRows')
    require(body, 'buildFeedListRows(', where,
            'row projection must delegate to the pure buildFeedListRows() — '
            'the inline version recomputed the whole drawer row array on '
            'every build (per-group filter re-scan)')
    forbid(body, '.filter(', where,
           'a per-group filter() here rescans the feed array per group on '
           'every build — that recomputation is the regression this guards')

    if FAILURES:
        print('LIST NOTIFICATION DISCIPLINE: %d violation(s)' % len(FAILURES))
        for msg in FAILURES:
            print('  FAIL: %s' % msg)
        sys.exit(1)
    print('list notification discipline: OK (onReadStatusChanged -> '
          'notifyKeysChanged, fetchAppend -> notifyAppended, '
          'onDataReloaded only from replace, FeedListView.listRows -> '
          'buildFeedListRows)')


if __name__ == '__main__':
    main()
