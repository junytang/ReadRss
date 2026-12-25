/** Text for the single background-sync summary notification. Pure so the
 *  wording/edge cases are unit-tested without the notification kit.
 *  Returns '' when there is nothing worth notifying. */
export function backgroundSummaryText(newArticles: number, failedFeeds: number): string {
  const added: number = Math.max(0, newArticles);
  const failed: number = Math.max(0, failedFeeds);
  if (added === 0 && failed === 0) {
    return '';
  }
  if (added > 0) {
    return failed > 0
      ? `新增 ${added} 篇未读文章，${failed} 个源失败`
      : `新增 ${added} 篇未读文章`;
  }
  return `${failed} 个源同步失败`;
}
