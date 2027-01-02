import {
  Article, FilterRule, FILTER_ACTION_HIDE, FILTER_ACTION_READ, FILTER_ACTION_STAR,
  FILTER_FIELD_ANY, FILTER_FIELD_AUTHOR, FILTER_FIELD_CONTENT, FILTER_FIELD_LINK,
  FILTER_FIELD_TITLE, FILTER_MATCH_REGEX,
} from '../model/Models';

/**
 * Lightweight article filter rules (mobile counterpart of RSS Guard's message
 * filters): a keyword or regular expression checked against title / content /
 * author / link, with one action — mark read, star, or hide — applied when a
 * newly fetched article is stored. Pure functions so both the DB insert path
 * and the unit tests share exactly one matching implementation.
 */

export interface FilterOutcome {
  hidden: boolean;
  markRead: boolean;
  star: boolean;
}

export function ruleFieldText(field: number, article: Article): string {
  switch (field) {
    case FILTER_FIELD_TITLE:
      return article.title;
    case FILTER_FIELD_CONTENT:
      return `${article.summary}\n${article.content}`;
    case FILTER_FIELD_AUTHOR:
      return article.author;
    case FILTER_FIELD_LINK:
      return article.link;
    case FILTER_FIELD_ANY:
      return `${article.title}\n${article.summary}\n${article.content}\n${article.author}\n${article.link}`;
    default:
      return article.title;
  }
}

/** True when `pattern` compiles as a JavaScript regular expression. */
export function isValidRegex(pattern: string): boolean {
  if (pattern.length === 0) {
    return false;
  }
  try {
    new RegExp(pattern, 'i');
    return true;
  } catch (error) {
    return false;
  }
}

/** Does one rule match this article? Disabled/empty rules never match. */
export function ruleMatches(rule: FilterRule, article: Article): boolean {
  if (!rule.enabled || rule.pattern.length === 0) {
    return false;
  }
  if (rule.feedId.length > 0 && rule.feedId !== article.feedId) {
    return false;
  }
  const text: string = ruleFieldText(rule.field, article);
  if (rule.matchMode === FILTER_MATCH_REGEX) {
    try {
      return new RegExp(rule.pattern, 'i').test(text);
    } catch (error) {
      return false;
    }
  }
  return text.toLowerCase().indexOf(rule.pattern.toLowerCase()) >= 0;
}

/** Combined action of every matching rule (actions accumulate). */
export function evaluateFilterRules(article: Article, rules: FilterRule[]): FilterOutcome {
  const outcome: FilterOutcome = { hidden: false, markRead: false, star: false };
  for (const rule of rules) {
    if (!ruleMatches(rule, article)) {
      continue;
    }
    if (rule.action === FILTER_ACTION_HIDE) {
      outcome.hidden = true;
    } else if (rule.action === FILTER_ACTION_STAR) {
      outcome.star = true;
    } else if (rule.action === FILTER_ACTION_READ) {
      outcome.markRead = true;
    }
  }
  return outcome;
}
