/**
 * 启椟移动端语义设计系统，与桌面端 `DurnDesignSystem.swift` 同源：
 * 科技蓝 #165DFF / 蒂芙尼蓝 #0ABAB5 · #81D8D0 / 灰 #F3F3F3 /
 * 深色 #10141C · #1A1F2B / 浅色 #FFFFFF · #F7F8FA / 警告橙红。
 *
 * 约束：
 * 1. 原始色值只允许出现在本文件，页面只消费语义 token；
 * 2. 深色不是浅色反转：品牌 / 强调 / 警告都取提亮变体，双主题正文 >= 4.5:1；
 * 3. `accent` 用作文字时必须是达标的 tealText（#0ABAB5 在白底只有 2.41:1），
 *    纯装饰图形才用 `accentGraphic`。
 */
export interface DurnTheme {
  bg: string;
  surface: string;
  text: string;
  subtext: string;
  primary: string;
  accent: string;
  accentGraphic: string;
  warning: string;
  border: string;
  onPrimary: string;
}

/** 外观三态：跟随系统 / 浅色 / 深色。与键盘共用同一份偏好，双端不会一浅一深。 */
export type AppearanceMode = 'system' | 'light' | 'dark';

/**
 * 把三态解析成实际明暗：只有 `system` 才跟随系统，显式浅 / 深不受系统切换影响。
 * 深色不是浅色反转——两套色值都在 makeTheme 里，这里只做选择。
 */
export function resolveDark(mode: AppearanceMode, systemIsDark: boolean): boolean {
  if (mode === 'dark') return true;
  if (mode === 'light') return false;
  return systemIsDark;
}

export function makeTheme(dark: boolean): DurnTheme {
  return dark
    ? {
        bg: '#10141C',
        surface: '#1A1F2B',
        text: '#F7F8FA',
        subtext: '#C7CDD9',
        primary: '#6E9BFF',
        accent: '#81D8D0',
        accentGraphic: '#81D8D0',
        warning: '#FF8A5C',
        border: '#394152',
        onPrimary: '#10141C',
      }
    : {
        bg: '#F7F8FA',
        surface: '#FFFFFF',
        text: '#10141C',
        subtext: '#4A5262',
        primary: '#165DFF',
        accent: '#0A7C78',
        accentGraphic: '#0ABAB5',
        warning: '#C2300A',
        border: '#D8DCE5',
        onPrimary: '#FFFFFF',
      };
}
