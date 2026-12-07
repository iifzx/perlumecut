import { AbilityConstant, Configuration, ConfigurationConstant, UIAbility, Want } from '@kit.AbilityKit';
import { settings } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { window } from '@kit.ArkUI';

const DOMAIN = 0x0000;

export default class EntryAbility extends UIAbility {
  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onCreate');
    // 最近工程卡片（r149）：点卡片里的工程会带 projectPath 拉起本 Ability。
    this.noteProjectFromWant(want);
    // 系统深浅色：UiProbe 开窗前读它，未手选主题时 Slint 窗口跟随系统（r144）。
    this.noteSystemTheme(this.context.config);
    // 系统字体缩放（r145）：同一时刻记下 fontSizeScale，UiProbe 开窗前送进 Slint。
    this.noteSystemFontScale(this.context.config);
    // 自动化夹具（r144）：`aa start ... --ps themeFollowTest 1` 让窗口
    // 忘掉手选主题一次，验证「未手选 → 跟随系统」。
    const follow = want.parameters?.['themeFollowTest'];
    if (follow !== undefined && String(follow) === '1') {
      AppStorage.setOrCreate<boolean>('themeFollowTest', true);
      hilog.info(DOMAIN, 'testTag', '%{public}s', 'theme follow fixture armed');
    }
    // 字体缩放夹具（r145）：`aa start ... --ps fontScaleTest 1.75` 绕过系统
    // 档位上限，验证 Rust 侧 0.5–1.5 的限幅。
    const fontTest = want.parameters?.['fontScaleTest'];
    if (fontTest !== undefined) {
      const value = Number(fontTest);
      if (Number.isFinite(value) && value > 0) {
        AppStorage.setOrCreate<number>('fontScaleTest', value);
        hilog.info(DOMAIN, 'testTag', '%{public}s', `font scale fixture armed: ${value}`);
      }
    }
  }

  onConfigurationUpdate(newConfig: Configuration): void {
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onConfigurationUpdate');
    this.noteSystemTheme(newConfig);
    this.noteSystemFontScale(newConfig);
  }

  // 桌面卡片已经在运行时再点一条：onNewWant 把新工程交给页面（r149）。
  onNewWant(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onNewWant');
    this.noteProjectFromWant(want);
  }

  // 卡片把工程路径放在 want.parameters.projectPath；UiProbe 开窗后消费，
  // 交给 Rust 的 open_project_later（沙箱内路径，不经过文件对话框）。
  private noteProjectFromWant(want: Want): void {
    const raw = want.parameters?.['projectPath'];
    if (raw === undefined || raw === null) {
      return;
    }
    const path = String(raw);
    if (path.length === 0) {
      return;
    }
    AppStorage.setOrCreate<string>('pendingProjectPath', path);
    hilog.info(DOMAIN, 'testTag', '%{public}s', `card asked for project: ${path}`);
  }

  private noteSystemTheme(config: Configuration): void {
    try {
      const dark = config.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
      AppStorage.setOrCreate<boolean>('systemDark', dark);
      hilog.info(DOMAIN, 'testTag', '%{public}s', `system theme: dark=${dark}`);
    } catch (err) {
      hilog.error(DOMAIN, 'testTag', 'Failed to read colorMode. Cause: %{public}s', JSON.stringify(err));
    }
  }

  private noteSystemFontScale(config: Configuration): void {
    try {
      // `Configuration.fontSizeScale` is 1 on this HarmonyOS build even when
      // the system font size is at its largest; the setting the System page
      // writes is readable through `settings.display.FONT_SCALE` (r145).
      let setting = 1;
      try {
        const raw = settings.getValueSync(this.context, settings.display.FONT_SCALE, '1');
        const parsed = Number(raw);
        if (Number.isFinite(parsed) && parsed > 0) {
          setting = parsed;
        }
      } catch (err) {
        hilog.error(DOMAIN, 'testTag', 'Failed to read display.FONT_SCALE. Cause: %{public}s', JSON.stringify(err));
      }
      const configured = config.fontSizeScale ?? 1;
      // A per-app font size, when the system supports one, wins; otherwise
      // the System page's own scale. The Rust side clamps to 0.5–1.5.
      const scale = Math.abs(configured - 1) > 0.001 ? configured : setting;
      AppStorage.setOrCreate<number>('systemFontScale', scale);
      hilog.info(DOMAIN, 'testTag', '%{public}s',
        `system font scale: ${scale} (config=${configured}, setting=${setting})`);
    } catch (err) {
      hilog.error(DOMAIN, 'testTag', 'Failed to read fontSizeScale. Cause: %{public}s', JSON.stringify(err));
    }
  }

  onDestroy(): void {
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onDestroy');
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    // Main window is created, set main page for this ability
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onWindowStageCreate');

    // M0 探针轮：入口临时切到 pages/UiProbe（官方 Slint 前端验证）；M1 换回消费级入口。
    windowStage.loadContent('pages/UiProbe', (err) => {
      if (err.code) {
        hilog.error(DOMAIN, 'testTag', 'Failed to load the content. Cause: %{public}s', JSON.stringify(err));
        return;
      }
      hilog.info(DOMAIN, 'testTag', 'Succeeded in loading the content.');
    });

    try {
      this.context.getApplicationContext().setColorMode(ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET);
    } catch (err) {
      hilog.error(DOMAIN, 'testTag', 'Failed to set colorMode. Cause: %{public}s', JSON.stringify(err));
    }

    // M0 探针：XComponent 要吃到整块 2880×1920，先按官方设计密度 1.816 换 1586×1057vp。
    try {
      const mainWindow = windowStage.getMainWindowSync();
      mainWindow.setWindowLayoutFullScreen(true);
      mainWindow.setWindowSystemBarEnable([]);
      hilog.info(DOMAIN, 'testTag', 'full screen layout enabled');
    } catch (err) {
      hilog.error(DOMAIN, 'testTag', 'Failed to enable full screen. Cause: %{public}s', JSON.stringify(err));
    }
  }

  onWindowStageDestroy(): void {
    // Main window is destroyed, release UI related resources
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onWindowStageDestroy');
  }

  onForeground(): void {
    // Ability has brought to foreground
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onForeground');
    // The System page can change the font size while this app is in the
    // background without a configuration update reaching it; re-read on the
    // way back so the interface follows (r145).
    this.noteSystemFontScale(this.context.config);
  }

  onBackground(): void {
    // Ability has back to background
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onBackground');
  }
}