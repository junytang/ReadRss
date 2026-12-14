import { Article } from './Models';

/**
 * LazyForEach row key: the article id ONLY. A key change makes LazyForEach
 * destroy and recreate the row node, so any mutable field in the key turns a
 * state flip into a node rebuild. With read/star in the key, scroll marking
 * rebuilt exactly the rows that keep rendering behind the immersive frosted
 * bar, the bar's material sampled the rebuild, and the background flashed on
 * every finger release (关闭滚动标记已读即不闪 —— the mark was the trigger).
 *
 * Read/star/icon visuals now re-render IN PLACE: ArticleRowView subscribes to
 * readStatusTick / feedIconTick / rowsTick and reads live state through its
 * liveArticleFor / iconSrcFor callbacks, so state changes never touch the key.
 * Same key = same article = reuse the node; a key change means the row now
 * shows a different article (identity replacement), which is the only case
 * where rebuilding the node is correct.
 */
export function articleRowKey(article: Article): string {
  return article.id;
}
