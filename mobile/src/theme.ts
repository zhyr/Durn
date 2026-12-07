/**
 * 启椟移动端语义设计系统，与桌面端语义色对齐：
 * 科技蓝（primary）/ 蒂芙尼蓝（accent）/ 灰阶 / 警告橙红，浅色深色跟随系统三态可用。
 */
export interface DurnTheme {
  bg: string;
  surface: string;
  text: string;
  subtext: string;
  primary: string;
  accent: string;
  warning: string;
  border: string;
}

export function makeTheme(dark: boolean): DurnTheme {
  return dark
    ? {
        bg: '#0F1115',
        surface: '#1A1D24',
        text: '#F5F5F7',
        subtext: '#9CA3AF',
        primary: '#3B82F6',
        accent: '#5EEAD4',
        warning: '#FB923C',
        border: '#2A2D34',
      }
    : {
        bg: '#F7F8FA',
        surface: '#FFFFFF',
        text: '#1A1A1A',
        subtext: '#6B7280',
        primary: '#2563EB',
        accent: '#0D9488',
        warning: '#EA580C',
        border: '#E5E7EB',
      };
}
