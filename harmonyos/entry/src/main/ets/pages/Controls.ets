export const PANEL: string = '#14161A';
export const INK: string = '#101216';
export const TEXT: string = '#F2FFFFFF';
export const DETAIL: string = '#C2FFFFFF';
export const FILL: string = '#282A2E';
export const EDGE: string = '#393B3E';
export const LIVE: string = '#3DDCB4';

@Component
export struct Segments {
  @Consume spacious: boolean;
  @Prop choices: ResourceStr[];
  @Prop selected: number;
  @Prop span: number;
  @Prop tall: number = 38;
  pick: (index: number) => void = () => {};

  build() {
    Row() {
      ForEach(this.choices, (label: ResourceStr, index: number) => {
        Text(label)
          .fontSize(this.spacious ? 16 : 13.5).maxLines(1).minFontSize(11).maxFontSize(this.spacious ? 16 : 13.5).fontWeight(FontWeight.Medium)
          .fontColor(index === this.selected ? INK : DETAIL)
          .backgroundColor(index === this.selected ? '#F1F1F1' : Color.Transparent)
          .borderRadius(20).height('100%').layoutWeight(1).textAlign(TextAlign.Center)
          .accessibilitySelected(index === this.selected).focusable(true)
          .onClick(() => this.pick(index))
      })
    }
    .width(this.spacious ? this.span * 1.22 : this.span).constraintSize({ maxWidth: '100%' })
    .height(this.spacious ? this.tall + 10 : this.tall).padding(3).borderRadius(24).backgroundColor(FILL)
  }
}

@Component
export struct Pill {
  @Consume spacious: boolean;
  @Prop label: ResourceStr;
  @Prop available: boolean = true;
  @Prop tall: number = 40;
  action: () => void = () => {};

  build() {
    Button(this.label, { type: ButtonType.Capsule })
      .fontSize(this.spacious ? 16 : 14).fontWeight(FontWeight.Medium).fontColor(this.available ? TEXT : '#99FFFFFF')
      .padding({ left: 18, right: 18 }).height(this.spacious ? this.tall + 10 : this.tall).constraintSize({ maxWidth: '100%' })
      .backgroundColor(FILL).border({ width: 1, color: EDGE })
      .onClick(() => {
        if (this.available) this.action();
      })
  }
}

@Component
export struct Setting {
  @Consume spacious: boolean;
  @Prop title: Resource;
  @Prop detail: ResourceStr;
  @Prop first: boolean = false;
  @Consume panelWidth: number;
  @BuilderParam control: () => void;

  @Builder
  Description() {
    Column({ space: 4 }) {
      Text(this.title).fontSize(this.spacious ? 18 : 15).fontWeight(FontWeight.Medium).fontColor(TEXT)
      if (this.detail !== '') {
        Text(this.detail).fontSize(this.spacious ? 15 : 12.5).lineHeight(this.spacious ? 21 : 17).fontColor(DETAIL)
      }
    }.alignItems(HorizontalAlign.Start).width('100%')
  }

  build() {
    Column() {
      if (!this.first) {
        Divider().color('#0FFFFFFF').strokeWidth(1)
      }
      if (this.panelWidth < 460) {
        Column({ space: 8 }) {
          this.Description()
          this.control()
        }.width('100%').alignItems(HorizontalAlign.Start).padding({ top: 12, bottom: 12 })
      } else {
        Row({ space: 20 }) {
          Column() {
            this.Description()
          }.layoutWeight(1)
          this.control()
        }.width('100%').constraintSize({ minHeight: this.spacious ? 84 : 58 })
          .padding({ top: this.spacious ? 16 : 9, bottom: this.spacious ? 16 : 9 })
      }
    }.width('100%')
  }
}

@Component
export struct SectionHeader {
  @Consume spacious: boolean;
  @Prop title: Resource;
  @Prop open: boolean;
  @Prop first: boolean = false;
  toggle: () => void = () => {};

  build() {
    Column() {
      if (!this.first) {
        Divider().color('#0FFFFFFF').strokeWidth(1)
      }
      Row({ space: 12 }) {
        Text(this.title).fontSize(this.spacious ? 18 : 15).fontWeight(FontWeight.Medium).fontColor(TEXT)
        Blank()
        Text(this.open ? '▾' : '▸').fontSize(this.spacious ? 20 : 17).fontColor(DETAIL)
      }.width('100%').constraintSize({ minHeight: this.spacious ? 64 : 48 })
        .padding({ top: this.spacious ? 14 : 10, bottom: this.spacious ? 14 : 10 })
        .accessibilityGroup(true).accessibilityText(this.title).focusable(true)
        .accessibilityDescription(this.open ? $r('app.string.fpv_a11y_section_open') :
          $r('app.string.fpv_a11y_section_closed'))
        .onClick(() => this.toggle())
    }.width('100%')
  }
}

@Component
export struct SwitchRow {
  @Prop title: Resource;
  @Prop detail: ResourceStr;
  @Prop checked: boolean;
  @Prop first: boolean = false;
  @Prop available: boolean = true;
  change: (value: boolean) => void = () => {};

  build() {
    Column() {
      Setting({ title: this.title, detail: this.detail, first: this.first }) {
        Row() {
          Row().width(24).height(24).borderRadius(12).backgroundColor(Color.White)
        }
        .justifyContent(this.checked ? FlexAlign.End : FlexAlign.Start)
        .width(50).height(30).padding(3).borderRadius(15)
        .backgroundColor(this.checked ? LIVE : EDGE)
        .accessibilityText(this.title).accessibilityChecked(this.checked)
      }
    }.enabled(this.available).opacity(this.available ? 1 : 0.45)
    .focusable(this.available).onClick(() => this.change(!this.checked))
  }
}

@Component
export struct Bars {
  @Prop snr: number;
  @Prop light: boolean = false;

  build() {
    Row({ space: 2 }) {
      ForEach([0, 15, 25, 35], (level: number, index: number) => {
        Column().width(3.2).height(4 + index * 3.5).borderRadius(1)
          .backgroundColor(this.snr >= level ? (this.light ? '#009E7D' : LIVE) :
            (this.light ? '#30000000' : '#28FFFFFF'))
      })
    }.alignItems(VerticalAlign.Bottom)
  }
}

@Component
export struct InfoFigure {
  @Prop name: string;
  @Prop value: string;
  @Prop unit: string;
  @Prop color: string;
  @Prop valueSize: number = 13;
  @Prop battery: number = -1;

  @Builder
  BatteryIcon() {
    Row({ space: 1 }) {
      Row() {
        Row().width(Math.max(1, Math.round(this.battery * 0.12))).height(6)
          .backgroundColor(this.color).borderRadius(1)
      }.width(14).height(8).border({ width: 1, color: this.color, radius: 2 }).padding(1)
      Row().width(2).height(4).backgroundColor(this.color).borderRadius(1)
    }.alignItems(VerticalAlign.Center)
  }

  build() {
    Row({ space: 4 }) {
      if (this.battery >= 0) {
        this.BatteryIcon()
      }
      Text() {
        if (this.name.length > 0) {
          Span(this.name).fontSize(10).fontColor(this.color)
        }
        Span(this.value).fontSize(this.valueSize).fontColor(this.color).fontWeight(FontWeight.Medium)
        if (this.unit.length > 0) {
          Span(this.unit).fontSize(10).fontColor(this.color)
        }
      }.fontColor(this.color).maxLines(1)
    }.alignItems(VerticalAlign.Center)
  }
}
