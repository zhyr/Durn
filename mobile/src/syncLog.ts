/**
 * 连接 / 授权 / 同步日志的展示辅助：按天分组、类型与结果文案。
 * 数据由原生层提供并已完成 7 天保留与条数上限清理，这里只负责展示。
 */

export type SyncLogKind = 'connect' | 'auth' | 'sync';
export type SyncLogResult = 'success' | 'failure' | 'rejected';

export interface SyncLogEntry {
  id: string;
  timeMs: number;
  kind: SyncLogKind;
  deviceID: string;
  deviceName: string;
  result: SyncLogResult;
  reason: string;
  /** 本次同步实际传输的记录条数；旧版本原生层可能不返回。 */
  recordCount?: number;
  /** 本次同步耗时（毫秒）。 */
  durationMs?: number;
  /** 是否走了记录级增量（false 表示全量）。 */
  incremental?: boolean;
}

export interface SyncLogDayGroup {
  /** YYYY-MM-DD（本地时区） */
  day: string;
  /** 今天 / 昨天 / YYYY-MM-DD */
  label: string;
  entries: SyncLogEntry[];
}

export function eventKindLabel(kind: SyncLogKind): string {
  switch (kind) {
    case 'connect':
      return '连接';
    case 'auth':
      return '授权';
    case 'sync':
      return '同步';
    default:
      return kind;
  }
}

export function resultLabel(result: SyncLogResult): string {
  switch (result) {
    case 'success':
      return '成功';
    case 'failure':
      return '失败';
    case 'rejected':
      return '被拒绝';
    default:
      return result;
  }
}

const pad2 = (n: number): string => String(n).padStart(2, '0');

function dayKey(ms: number): string {
  const d = new Date(ms);
  return `${d.getFullYear()}-${pad2(d.getMonth() + 1)}-${pad2(d.getDate())}`;
}

/** HH:mm（本地时区）。 */
export function formatLogTime(ms: number): string {
  const d = new Date(ms);
  return `${pad2(d.getHours())}:${pad2(d.getMinutes())}`;
}

function dayLabel(day: string, nowMs: number): string {
  if (day === dayKey(nowMs)) return '今天';
  // 用本地日历日回退一天，避免直接用 24h 在夏令时边界出错。
  const yesterday = new Date(nowMs);
  yesterday.setDate(yesterday.getDate() - 1);
  if (day === dayKey(yesterday.getTime())) return '昨天';
  return day;
}

/**
 * 按本地日历日分组，最新的一天在前，组内记录也按时间倒序。
 * 不修改入参。
 */
export function groupSyncLogByDay(
  entries: SyncLogEntry[],
  nowMs: number = Date.now(),
): SyncLogDayGroup[] {
  const sorted = [...entries].sort((a, b) => b.timeMs - a.timeMs);
  const groups = new Map<string, SyncLogEntry[]>();
  for (const entry of sorted) {
    const key = dayKey(entry.timeMs);
    const list = groups.get(key);
    if (list) list.push(entry);
    else groups.set(key, [entry]);
  }
  return Array.from(groups, ([day, dayEntries]) => ({
    day,
    label: dayLabel(day, nowMs),
    entries: dayEntries,
  }));
}
