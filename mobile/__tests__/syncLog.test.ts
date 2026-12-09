import {
  eventKindLabel,
  formatLogTime,
  groupSyncLogByDay,
  resultLabel,
  type SyncLogEntry,
} from '../src/syncLog';

function entry(
  id: string,
  timeMs: number,
  overrides: Partial<SyncLogEntry> = {},
): SyncLogEntry {
  return {
    id,
    timeMs,
    kind: 'sync',
    deviceID: 'device',
    deviceName: 'Mac',
    result: 'success',
    reason: '',
    ...overrides,
  };
}

describe('syncLog', () => {
  test('按天分组并标出今天/昨天，组内与组间均为最新在前', () => {
    const now = new Date(2026, 11, 9, 12, 0, 0).getTime();
    const todayEarlier = new Date(2026, 11, 9, 9, 5, 0).getTime();
    const yesterday = new Date(2026, 11, 8, 23, 30, 0).getTime();
    const sixDaysAgo = new Date(2026, 11, 3, 8, 0, 0).getTime();

    const groups = groupSyncLogByDay(
      [
        entry('yesterday', yesterday),
        entry('today', now),
        entry('old', sixDaysAgo),
        entry('today-earlier', todayEarlier),
      ],
      now,
    );

    expect(groups.map(g => g.label)).toEqual(['今天', '昨天', '2026-12-03']);
    expect(groups[0].entries.map(e => e.id)).toEqual(['today', 'today-earlier']);
    expect(groups[1].entries.map(e => e.id)).toEqual(['yesterday']);
    expect(groups[2].entries.map(e => e.id)).toEqual(['old']);
  });

  test('事件类型与结果文案', () => {
    expect(eventKindLabel('connect')).toBe('连接');
    expect(eventKindLabel('auth')).toBe('授权');
    expect(eventKindLabel('sync')).toBe('同步');
    expect(resultLabel('success')).toBe('成功');
    expect(resultLabel('failure')).toBe('失败');
    expect(resultLabel('rejected')).toBe('被拒绝');
  });

  test('时间按本地时区补零显示为 HH:mm', () => {
    const ms = new Date(2026, 11, 9, 7, 4, 0).getTime();
    expect(formatLogTime(ms)).toBe('07:04');
  });
});
