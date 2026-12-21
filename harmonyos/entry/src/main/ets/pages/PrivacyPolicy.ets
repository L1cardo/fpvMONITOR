import { DETAIL, EDGE, FILL, INK, LIVE, TEXT } from './Controls';

interface PrivacySection {
  title: Resource;
  body: Resource;
}

const SECTIONS: PrivacySection[] = [
  {
    title: $r('app.string.privacy_section_info_title'),
    body: $r('app.string.privacy_section_info_body')
  },
  {
    title: $r('app.string.privacy_section_use_title'),
    body: $r('app.string.privacy_section_use_body')
  },
  {
    title: $r('app.string.privacy_section_storage_title'),
    body: $r('app.string.privacy_section_storage_body')
  },
  {
    title: $r('app.string.privacy_section_permissions_title'),
    body: $r('app.string.privacy_section_permissions_body')
  },
  {
    title: $r('app.string.privacy_section_sharing_title'),
    body: $r('app.string.privacy_section_sharing_body')
  },
  {
    title: $r('app.string.privacy_section_rights_title'),
    body: $r('app.string.privacy_section_rights_body')
  },
  {
    title: $r('app.string.privacy_section_security_title'),
    body: $r('app.string.privacy_section_security_body')
  },
  {
    title: $r('app.string.privacy_section_children_title'),
    body: $r('app.string.privacy_section_children_body')
  },
  {
    title: $r('app.string.privacy_section_changes_title'),
    body: $r('app.string.privacy_section_changes_body')
  },
  {
    title: $r('app.string.privacy_section_contact_title'),
    body: $r('app.string.privacy_section_contact_body')
  }
];

@Entry
@Component
struct PrivacyPolicy {
  build() {
    Column() {
      Row({ space: 12 }) {
        Button($r('app.string.privacy_back'), { type: ButtonType.Capsule })
          .fontSize(14).fontColor(TEXT).backgroundColor(FILL)
          .border({ width: 1, color: EDGE })
          .height(36).padding({ left: 18, right: 18 })
          .onClick(() => this.getUIContext().getRouter().back())
        Text($r('app.string.privacy_policy_title'))
          .fontSize(22).fontWeight(FontWeight.Bold).fontColor(TEXT)
          .layoutWeight(1).maxLines(1)
      }
      .width('100%').padding({ left: 24, right: 24, top: 18, bottom: 10 })
      Scroll() {
        Column({ space: 18 }) {
          Text($r('app.string.privacy_policy_updated'))
            .fontSize(13).fontColor(DETAIL).width('100%')
          Text($r('app.string.privacy_policy_intro'))
            .fontSize(15).lineHeight(23).fontColor(TEXT).width('100%')
          ForEach(SECTIONS, (section: PrivacySection) => {
            Column({ space: 6 }) {
              Text(section.title)
                .fontSize(17).fontWeight(FontWeight.Medium).fontColor(TEXT)
              Text(section.body)
                .fontSize(14.5).lineHeight(22).fontColor(DETAIL)
            }
            .width('100%').alignItems(HorizontalAlign.Start)
          }, (_section: PrivacySection, index: number) => index.toString())
        }
        .width('100%').constraintSize({ maxWidth: 760 })
        .padding({ left: 24, right: 24, bottom: 32 })
      }
      .layoutWeight(1).width('100%').scrollBar(BarState.Auto).align(Alignment.Top)
    }
    .width('100%').height('100%').backgroundColor(INK)
    .expandSafeArea([SafeAreaType.SYSTEM, SafeAreaType.CUTOUT])
  }
}
