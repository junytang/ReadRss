#!/usr/bin/env python3
"""Architecture guard for the article list's LazyForEach notification discipline.

The "screen blinks while scrolling" regression class comes from
ArticleListView's hot paths calling the heavy full-list notification
(dataSource.replace -> onDataReloaded) where a targeted one is required:

  - finger release -> markScrolledArticles flips out-of-viewport unread rows
    -> readStatusTick -> onReadStatusChanged: a replace() here re-keyed and
    re-anchored the whole list (visible blink). Must notifyKeysChanged().
  - onReachEnd -> loadMore / expandToFullPage chunks -> fetchAppend: a
    replace() here re-anchored the list mid-fling. Must notifyAppended().
  - markScrolledArticles itself must publish exactly ONE tick for the whole
    batch (silent markRead + one notifyChanged), never a per-row tick.

Since the immersive-bar flash fix, row identity is the article id ONLY
(RowIdentity.articleRowKey) and mutable display state re-renders rows IN
PLACE: ArticleRowView subscribes to readStatusTick / rowsTick / feedIconTick
and reads live state through its liveArticleFor / iconSrcFor callbacks, while
ArticleListView mutates article fields in place (never swaps array elements —
a swap breaks every closure captured on the old object and used to change the
row key, rebuilding the rows behind the frosted bar). This script also guards
that wiring.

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
ARV_PATH = os.path.join(ROOT, 'harmony', 'entry', 'src', 'main', 'ets',
                        'components', 'ArticleRowView.ets')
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
    a definition boundary before the name and the parameter list to be
    followed by an optional return type and an opening brace. Raises if the
    definition is missing so a rename cannot silently void the guard."""
    pos = 0
    while True:
        start = src.find(name + '(', pos)
        if start < 0:
            raise AssertionError('method not found: %s' % name)
        pos = start + 1
        # Definition boundary: the char before the name must not be part of a
        # longer identifier (`reloadSyncList(` must NOT satisfy a `load(`
        # lookup) nor a member access (`this.load(` call sites).
        if start > 0 and (src[start - 1].isalnum() or src[start - 1] in '_$.'):
            continue
        close = src.find(')', start)
        if close < 0:
            continue
        after = src[close + 1:close + 80]
        # Optional return type then '{' — '|' covers union returns like
        # `): Article | undefined {`.
        if not re.match(r'\s*(\:\s*[A-Za-z0-9_<>\[\], |.]*\s*)?\{', after):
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
    arv = read(ARV_PATH)
    # File-level checks run on comment-stripped source so explanatory
    # comments cannot trip a forbid (or mask a require).
    alv_code = strip_comments(alv)
    arv_code = strip_comments(arv)

    # --- ArticleListView wiring (the struct Hypium cannot instantiate) ---
    where = 'ArticleListView.onReadStatusChanged'
    body = method_body(alv, 'onReadStatusChanged')
    require(body, 'notifyKeysChanged(', where,
            'the optimistic-mark tick must notify only key-changed rows')
    require(body, "bumpTick('rowsTick')", where,
            'a row re-rendering on its own readStatusTick may run BEFORE '
            'this @Watch applied the diffs (subscriber order carries no '
            'contract — same class as the icon map in onFeedIconChanged), '
            'and that tick is already consumed: ReadingView marks are not '
            'pre-flipped list-side, so without the post-projection bump '
            'mounted rows stay stale (split mode / returning to the list)')
    if body.index('readStatusStore.applyTo(') > body.index("bumpTick('rowsTick')"):
        fail('%s must bump rowsTick AFTER applyTo — the bump re-arms rows '
             'to re-read the projected array' % where)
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

    # --- Scroll marking: Android-aligned sweep, no cursor ---
    # Android FlowPage.kt re-sweeps EVERYTHING above the first visible row on
    # every scroll stop — no cursor, no mark-once. A cursor made a
    # manually-reverted row (scroll-marked read, then hand-marked unread)
    # permanently immune to scroll marking once it sat above the cursor
    # (滚出屏幕手动标未读后再滚出仍为未读). The sweep flips only unread rows,
    # so steady-state scrolling does the same work as the old cursor.
    where = 'ArticleListView.markScrolledArticles'
    body = method_body(alv, 'markScrolledArticles')
    require(body, 'collectScrollMarkIndices(', where,
            'the sweep must come from the pure collectScrollMarkIndices() '
            '(unit-tested Android-aligned semantics)')
    require(body, 'this.firstVisibleGen !== this.layoutGen', where,
            'a viewport index reported against a REPLACED array must not '
            'drive marking — the generation guard blocks it until the List '
            're-reports')
    require(body, 'this.userScrolledSinceLayout', where,
            'the full sweep has no MAX_SCROLL_MARK_STEP re-anchor anymore, '
            'so a stale large onScrollIndex accepted through the normal '
            'branch (a cancelled pre-switch fling delivered after the '
            'context-switch guard lifts) would mass-mark EVERYTHING above '
            'the viewport — only settles that followed genuine user '
            'scrolling may sweep')
    # unseenArticleIds ("inserted while backgrounded, never seen") must be
    # cleared only AFTER the stale-viewport guard; clearing from a stale
    # onScrollIndex would drop the exemption and scroll-mark unseen rows.
    seen_pos = alv.find('markVisibleArticlesSeen(start, end)')
    suppress_pos = alv.find('if (this.suppressScrollMark) {')
    if seen_pos < 0 or suppress_pos < 0 or seen_pos < suppress_pos:
        fail('ArticleListView.markVisibleArticlesSeen must be called after the '
             'suppressScrollMark stale-viewport guard')

    forbid(alv_code, 'lastMarkedId', 'ArticleListView',
           'a mark cursor (id or index) makes manually-reverted rows '
           'permanently immune to scroll marking — Android re-sweeps above '
           'the viewport on every settle')
    forbid(alv_code, 'planScrollMark', 'ArticleListView',
           'the cursor-based planner is gone; marking uses the '
           'collectScrollMarkIndices sweep')

    where = 'ArticleListView.onDidScroll'
    require(alv_code, 'this.userScrolledSinceLayout = true', where,
            'genuine scrolling (Dragging/Inertial) must re-arm the sweep '
            'after a replacement or context switch cleared the flag')
    where = 'ArticleListView.setArticles'
    require(alv_code, 'this.userScrolledSinceLayout = false', where,
            'every full replacement must disarm the sweep until the user '
            'actually scrolls against the new rows')
    where = 'ArticleListView.beginContextSwitch'
    require(alv_code, 'this.userScrolledSinceLayout = false', where,
            'the pre-switch scroll (including a cancelled fling) must not '
            'count as scrolling against the incoming rows')

    where = 'ArticleListView.setArticles'
    body = method_body(alv, 'setArticles')
    require(body, 'this.layoutGen++', where,
            'every full replacement must bump the array generation so a '
            'stale firstVisibleIndex cannot drive scroll marking')
    require(body, 'this.firstVisibleGen', where,
            'the replacement must accept or invalidate the reported viewport '
            'index (same anchor id -> accept, otherwise wait for re-report)')

    require(alv, '.cachedCount(', 'ArticleListView',
            'LazyForEach without an explicit cache window flashes blank rows '
            'on fast flings')
    require(alv, 'articleRowKey(', 'ArticleListView',
            'the LazyForEach keyGenerator must be articleRowKey '
            '(the article id ONLY) — a state-bearing key made LazyForEach '
            'destroy/rebuild the rows still rendering behind the immersive '
            'frosted bar on every mark (导航栏背景闪一下)')
    forbid(alv_code, 'withReadState', 'ArticleListView',
           'element swaps break closures captured on the old object AND used '
           'to change the row key (node rebuild behind the frosted bar)')
    forbid(alv_code, 'withStarredState', 'ArticleListView',
           'element swaps break closures captured on the old object AND used '
           'to change the row key (node rebuild behind the frosted bar)')
    forbid(alv_code, 'notifyRowsChanged', 'ArticleListView',
           'same-key rows are never re-rendered by LazyForEach '
           '(faqs-arkui-828) — rows re-read icons via their feedIconTick '
           'subscription instead')

    # --- In-place row state: id-only key + live lookups + row-side ticks ---
    where = 'ArticleListView.markScrolledArticles'
    body = method_body(alv, 'markScrolledArticles')
    require(body, 'article.isRead = true', where,
            'scroll marking must flip the field in place (live closures + '
            'in-place row re-render)')
    forbid(body, 'this.articles[i] =', where,
           'element swaps break live closures and change nothing visible '
           '(id-only key: same id, same node)')

    for name in ('setLocalRead', 'setLocalStarred'):
        where = 'ArticleListView.%s' % name
        body = method_body(alv, name)
        forbid(body, 'this.articles[i] =', where,
               'element swaps break live closures and change nothing visible '
               '(id-only key: same id, same node)')
        require(body, "bumpTick('rowsTick')", where,
                'the revert path has no store publish, so reused rows must '
                'be woken by rowsTick to re-read the flipped field')

    where = 'ArticleListView.setArticles'
    body = method_body(alv, 'setArticles')
    require(body, "bumpTick('rowsTick')", where,
            'a reload must wake reused (same-id) rows to re-read the fresh '
            'array — LazyForEach re-renders nothing when the key is unchanged')
    require(body, 'this.articleMap = undefined', where,
            'the id -> live element map must be invalidated on every reload')

    where = 'ArticleListView.articleById'
    body = method_body(alv, 'articleById')
    require(body, 'this.articleMap', where,
            'rows resolve live state through the id map built here')

    where = 'ArticleListView.articleItem'
    body = method_body(alv, 'articleItem')
    require(body, 'liveArticleFor:', where,
            'rows must receive the live-array lookup callback (mutable state '
            'lives outside the id-only row key)')
    require(body, 'iconSrcFor:', where,
            'rows must receive the live icon-src callback')
    require(body, 'articleById(', where,
            'long-press menu state must be resolved from the live list')

    for name in ('performSwipeAction', 'swipeActionIcon'):
        where = 'ArticleListView.%s' % name
        body = method_body(alv, name)
        require(body, 'articleById(', where,
                'swipe state must be resolved live by id — a reused node\'s '
                'closure can hold an element from before a reload')

    # --- ArticleRowView: in-place re-render ticks + live lookups ---
    where = 'ArticleRowView'
    for tick in ('readStatusTick', 'rowsTick', 'feedIconTick'):
        require(arv_code, "@StorageProp('%s')" % tick, where,
                'rows must re-render in place when %s bumps (state lives '
                'outside the id-only row key)' % tick)
    require(arv_code, 'liveArticleFor:', where,
            'rows read read/star state through the live-array callback')
    require(arv_code, 'iconSrcFor:', where,
            'rows read icon src through the live callback')
    forbid(arv_code, '@Prop feedIconSrc', where,
           'a static @Prop icon never refreshes on a reused node (same id, '
           'same key) — icons must come from iconSrcFor')

    # Dependency anchors: ArkUI's minimal update only refreshes bindings that
    # READ the changed state variable during the previous render
    # (arkts-state-management-introduce 收集依赖). The display helpers must
    # read the ticks inside their binding-evaluation path, or a tick bump
    # marks nothing dirty and the row never re-renders (the 滚动标记已读
    # completely-invisible regression).
    for name in ('isReadNow', 'isStarredNow'):
        where = 'ArticleRowView.%s' % name
        body = method_body(arv, name)
        require(body, 'this.readStatusTick', where,
                'read/star bindings must read readStatusTick during render '
                'to be registered for minimal-update refresh')
        require(body, 'this.rowsTick', where,
                'read/star bindings must read rowsTick during render to be '
                'registered for minimal-update refresh')
    where = 'ArticleRowView.iconSrcNow'
    body = method_body(arv, 'iconSrcNow')
    require(body, 'this.feedIconTick', where,
            'icon bindings must read feedIconTick during render to be '
            'registered for minimal-update refresh')
    require(body, 'this.rowsTick', where,
            'icon bindings must read rowsTick during render to be registered '
            'for minimal-update refresh')

    # Live content accessors: title/summary/feedTitle/image/date change only
    # through a reload (setArticles bumps rowsTick), so the text bindings must
    # read rowsTick during render — otherwise a reused same-id node keeps
    # showing the pre-reload text (sync INSERT OR REPLACE / feedTitle
    # backfill) until it scrolls out and recycles.
    for name in ('titleNow', 'summaryNow', 'feedTitleNow', 'imageUrlNow',
                 'publishedAtNow'):
        where = 'ArticleRowView.%s' % name
        body = method_body(arv, name)
        require(body, 'this.rowsTick', where,
                'content bindings must read rowsTick during render to be '
                'registered for minimal-update refresh (setArticles bumps it '
                'on every content change)')
        require(arv_code, 'this.%s()' % name, 'ArticleRowView.build',
                'build must render content through the live accessor %s' % name)

    # --- Swipe toggles: baseline captured BEFORE the in-place flip ---
    # setLocalRead/setLocalStarred flip the shared live element IN PLACE, so
    # reading article.isRead/isStarred AFTER the flip passes the NEW value as
    # the store baseline; StatusDiffs then sees target === baseline, drops
    # the diff and the swipe never persists (UI flips, DB/server never hear).
    where = 'ArticleListView.toggleRead'
    body = method_body(alv, 'toggleRead')
    require(body, 'const wasRead: boolean = article.isRead', where,
            'the pre-flip baseline must be captured before setLocalRead '
            'flips the live element in place')
    require(body, 'markRead(article.id, !read, !wasRead', where,
            'the store baseline must be the captured pre-flip value, not the '
            'post-flip article field')
    where = 'ArticleListView.toggleStar'
    body = method_body(alv, 'toggleStar')
    require(body, 'const wasStarred: boolean = article.isStarred', where,
            'the pre-flip baseline must be captured before setLocalStarred '
            'flips the live element in place')
    require(body, 'markStarred(article.id, starred, wasStarred', where,
            'the store baseline must be the captured pre-flip value, not the '
            'post-flip article field')

    # --- Icon tick ordering: map rebuild strictly before rows re-read ---
    where = 'ArticleListView.onFeedIconChanged'
    body = method_body(alv, 'onFeedIconChanged')
    require(body, 'rebuildIconMap()', where,
            'the icon src map must be rebuilt when the icon tick fires')
    require(body, "bumpTick('rowsTick')", where,
            'listener order between this @Watch and the rows\' own '
            'feedIconTick re-render is undefined; the rowsTick bump AFTER '
            'rebuildIconMap() guarantees every mounted row re-reads the '
            'fresh icon map regardless of order')

    # --- Filter capsule hit-test: the wrapper node IS the topmost band node ---
    # FilterBarView is a custom component mounted directly in the article
    # Stack; its WRAPPER node defaults to HitTestMode.Default, which blocks
    # the list sibling across the whole bottom band (dead clicks near the
    # capsule). HdsTabs' internal Transparent cannot unblock past the
    # wrapper — only the topmost overlapping node decides (ts-appendix-enums),
    # so the usage site must chain Transparent itself.
    where = 'ArticleListView FilterBarView usage'
    idx = alv_code.find('FilterBarView({')
    if idx < 0:
        fail('ArticleListView must mount FilterBarView (bottom filter capsule)')
    usage = alv_code[idx:idx + 1200]
    require(usage, '.hitTestBehavior(HitTestMode.Transparent)', where,
            'the custom-component wrapper is the Stack\'s direct child and '
            'therefore the TOPMOST node of the bottom band; its Default '
            'hit-test mode blocks the list across the whole 144vp band and '
            'HdsTabs\' own Transparent cannot unblock past it — clicks near '
            'the capsule were dead')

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

    # --- Module-scope @Builder passed as a CustomBuilder crashes at runtime ---
    # A top-level `@Builder function` compiled into a context without
    # observeComponentCreation2; passing it as `builder: <fn>` (e.g. a title
    # bar bottomBuilder) compiled fine but threw
    # "TypeError: Cannot read property observeComponentCreation2 of undefined"
    # on page open. Hypium cannot instantiate those UI trees, so guard the
    # source shape: builders must be component methods (or @BuilderParam).
    ets_root = os.path.join(ROOT, 'harmony', 'entry', 'src', 'main', 'ets')
    for dirpath, _dirnames, filenames in os.walk(ets_root):
        for filename in filenames:
            if not filename.endswith('.ets'):
                continue
            path = os.path.join(dirpath, filename)
            text = read(path)
            if re.search(r'(?m)^@Builder\s*\n\s*function\s', text) or \
               re.search(r'(?m)^@Builder\s+function\s', text):
                fail('%s declares a module-scope @Builder function — passing it '
                     'as a CustomBuilder crashes at runtime '
                     '(observeComponentCreation2 undefined); use a component '
                     '@Builder method instead' % os.path.relpath(path, ROOT))

    if FAILURES:
        print('LIST NOTIFICATION DISCIPLINE: %d violation(s)' % len(FAILURES))
        for msg in FAILURES:
            print('  FAIL: %s' % msg)
        sys.exit(1)
    print('list notification discipline: OK (id-only row key + in-place '
          'mutations + row-side ticks (readStatusTick/rowsTick/feedIconTick) '
          '+ live lookups (articleById/liveArticleFor/iconSrcFor), '
          'Android-aligned scroll-mark sweep (collectScrollMarkIndices + '
          'generation guard, no cursor), '
          'onDataReloaded only from replace, FilterBarView wrapper '
          'Transparent hit-test, FeedListView.listRows -> '
          'buildFeedListRows)')


if __name__ == '__main__':
    main()
