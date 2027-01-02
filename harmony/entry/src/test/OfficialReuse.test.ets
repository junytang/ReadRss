import { describe, it, expect } from '@ohos/hypium';
import { BreakpointType } from '../main/ets/common/BreakpointSystem';
import { FormatDate } from '../main/ets/common/DateFormatUtil';

/** Covers the helpers reused from HarmonyOS_Samples/sample_in_harmonyos. */
export default function officialReuseTest(): void {
  describe('Official sample reuse (BreakpointType / FormatDate)', () => {
    it('BreakpointType resolves values per width breakpoint', 0, () => {
      const type: BreakpointType<string> = new BreakpointType<string>({
        sm: 's', md: 'm', lg: 'l', xl: 'x',
      });
      expect(type.getValue(WidthBreakpoint.WIDTH_SM)).assertEqual('s');
      expect(type.getValue(WidthBreakpoint.WIDTH_MD)).assertEqual('m');
      expect(type.getValue(WidthBreakpoint.WIDTH_LG)).assertEqual('l');
      expect(type.getValue(WidthBreakpoint.WIDTH_XL)).assertEqual('x');
      // xs is optional in BreakpointTypes and falls back to sm.
      expect(type.getValue(WidthBreakpoint.WIDTH_XS)).assertEqual('s');
    });

    it('FormatDate keeps the previous hand-written time formats', 0, () => {
      const date: Date = new Date(2026, 0, 2, 9, 5, 7);
      expect(FormatDate.formatDate(date, 'YYYY-MM-DD HH:mm')).assertEqual('2026-01-02 09:05');
      expect(FormatDate.formatDate(date, 'YYYY-M-D H:mm')).assertEqual('2026-1-2 9:05');
      expect(FormatDate.formatDate(date, 'H:mm')).assertEqual('9:05');
      expect(FormatDate.formatDate(date, 'HH:mm:ss')).assertEqual('09:05:07');
    });
  });
}
