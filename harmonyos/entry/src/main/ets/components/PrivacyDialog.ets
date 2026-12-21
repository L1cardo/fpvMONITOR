import { DETAIL, EDGE, FILL, INK, LIVE, TEXT } from '../pages/Controls';

@CustomDialog
export struct PrivacyDialog {
  controller: CustomDialogController;
  onAgree: () => void = () => {};
  onDecline: () => void = () => {};
  onReadPolicy: () => void = () => {};

  build() {
    Column({ space: 16 }) {
      Text($r('app.string.privacy_dialog_title'))
        .fontSize(22).fontWeight(FontWeight.Bold).fontColor(TEXT)
        .width('100%').textAlign(TextAlign.Start)
      Text() {
        Span($r('app.string.privacy_dialog_body_prefix'))
        Span($r('app.string.privacy_policy_link'))
          .fontColor(LIVE).fontWeight(FontWeight.Medium)
          .decoration({ type: TextDecorationType.Underline, color: LIVE })
          .onClick(() => this.onReadPolicy())
        Span($r('app.string.privacy_dialog_body_suffix'))
      }
      .fontSize(15).lineHeight(23).fontColor(DETAIL).width('100%')
      Row({ space: 12 }) {
        Button($r('app.string.privacy_decline'), { type: ButtonType.Capsule })
          .fontSize(14).fontColor(TEXT).backgroundColor(FILL)
          .border({ width: 1, color: EDGE })
          .height(42).layoutWeight(1)
          .onClick(() => this.onDecline())
        Button($r('app.string.privacy_agree'), { type: ButtonType.Capsule })
          .fontSize(14).fontWeight(FontWeight.Medium).fontColor(INK).backgroundColor(LIVE)
          .height(42).layoutWeight(1)
          .onClick(() => this.onAgree())
      }
      .width('100%')
    }
    .width('100%').padding({ left: 24, right: 24, top: 24, bottom: 20 })
  }
}
