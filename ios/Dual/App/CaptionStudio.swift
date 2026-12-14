import SwiftUI
import CoreImage

enum CaptionPreset: String, CaseIterable {
 case video = "看视频", study = "学外语", meeting = "开会"

 private var key: String { "captions.preset." + rawValue }

 func save(_ settings: AppSettings, in defaults: UserDefaults = .standard) {
  var copy = settings
  copy.languages = LanguageSettings()
  defaults.set(copy.encoded(), forKey: key)
 }

 func load(into settings: inout AppSettings, from defaults: UserDefaults = .standard) {
  var chosen = AppSettings()
  if let data = defaults.data(forKey: key) {
   chosen = .decode(data)
  } else {
   switch self {
   case .video:
    chosen.pipShape = .strip
    chosen.style.apply(.gold)
    chosen.style.lines = 1
   case .study:
    chosen.pipShape = .card
    chosen.style.apply(.mint)
    chosen.style.originalSize = 36
    chosen.style.lines = 3
   case .meeting:
    chosen.pipShape = .square
    chosen.style.apply(.blue)
    chosen.style.lines = 4
    chosen.style.translationFirst = true
   }
  }
  chosen.languages = settings.languages
  settings = chosen
 }
}

@available(iOS 26.0, *)
struct CaptionStudio: View {
 @Binding var settings: AppSettings
 @Environment(\.dismiss) private var dismiss
 @State private var saved = ""

 var body: some View {
  NavigationStack {
   VStack(spacing: 12) {
    CaptionExample(settings: settings)
     .frame(height: 158)
     .accessibilityIdentifier("settings.preview")
    ScrollView {
     VStack(alignment: .leading, spacing: 12) {
      SectionCard {
       HStack(spacing: 6) {
        ForEach(CaptionPreset.allCases, id: \.self) { preset in
         Button(preset.rawValue) { preset.load(into: &settings); saved = "" }
          .buttonStyle(DualQuietButtonStyle())
        }
        Spacer(minLength: 0)
        Menu {
         ForEach(CaptionPreset.allCases, id: \.self) { preset in
          Button("保存到「\(preset.rawValue)」") {
           preset.save(settings)
           saved = "已保存到「\(preset.rawValue)」"
          }
         }
        } label: { Image(systemName: "square.and.arrow.down").frame(width: 40, height: 44) }
         .accessibilityLabel("保存当前样式")
       }.padding(.horizontal, 10).padding(.vertical, 6)
       if !saved.isEmpty { DualNote(text: saved) }
       DualDivider()
       ScrollView(.horizontal) {
        HStack(spacing: 10) {
         ForEach(CaptionPalette.allCases, id: \.self) { theme in
          Button { settings.style.apply(theme) } label: {
           VStack {
            let rgb = theme.background
            Text("Aa").font(.headline)
             .foregroundStyle(Color(uiColor: CaptionRenderer.uiColor(theme.translation)))
             .frame(width: 53, height: 40)
             .background(Color(red: Double(rgb >> 16) / 255, green: Double((rgb >> 8) & 255) / 255,
                               blue: Double(rgb & 255) / 255), in: RoundedRectangle(cornerRadius: 10))
             .overlay(RoundedRectangle(cornerRadius: 10).stroke(settings.style.theme == theme ? DualTheme.contrast : DualTheme.divider, lineWidth: 2))
            Text(theme.rawValue).font(.caption)
           }
          }.buttonStyle(.plain).accessibilityLabel(theme.rawValue)
           .accessibilityAddTraits(settings.style.theme == theme ? .isSelected : [])
         }
        }.padding(14)
       }.scrollIndicators(.hidden)
       DualDivider()
       Picker("内容显示", selection: $settings.display) {
        ForEach(DisplayMode.allCases) { Text($0.title).tag($0) }
       }.pickerStyle(.segmented).padding(12)
      }
      DualHeader(title: "窗口比例")
      SectionCard {
       LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 3), spacing: 8) {
        ForEach(PiPShape.allCases.filter { $0 != .classic }) { shape in
         let selected = settings.pipShape == shape
         Button { settings.pipShape = shape } label: {
          VStack(spacing: 5) {
           RoundedRectangle(cornerRadius: 3).stroke(lineWidth: 1.5)
            .aspectRatio(aspect(shape), contentMode: .fit).frame(width: 45, height: 30)
           Text(shape.title).font(.caption)
          }.frame(maxWidth: .infinity).frame(height: 68)
           .foregroundStyle(selected ? DualTheme.onContrast : DualTheme.text)
           .background(selected ? DualTheme.contrast : DualTheme.control, in: RoundedRectangle(cornerRadius: 12))
         }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
        }
       }.padding(12)
       Button("经典 · 随字号与行数自动调整") { settings.pipShape = .classic }
        .buttonStyle(DualQuietButtonStyle())
        .overlay(Capsule().stroke(settings.pipShape == .classic ? DualTheme.text : Color.clear))
       DualNote(text: "画幅决定形状；在系统画中画上双指缩放可改变实际大小。").padding(.top, 10)
      }
      lane("译文", original: false)
      lane("原文", original: true)
      SectionCard {
       Stepper("每种文字最多 \(settings.style.lines) 行", value: $settings.style.lines, in: SubtitleStyle.lineRange)
        .padding(14).accessibilityIdentifier("settings.lines")
       DualDivider()
       Toggle("译文在上", isOn: $settings.style.translationFirst).padding(14)
       DualDivider()
       Picker("窗内位置", selection: $settings.style.position) {
        ForEach(CaptionPosition.allCases) { Text($0.title).tag($0) }
       }.pickerStyle(.segmented).padding(12)
       let actual = CaptionTypography.make(settings, hasNotice: false, hasCaption: true).lines
       if actual < settings.style.lines { DualNote(text: "当前画幅每种文字可放 \(actual) 行，换高一些的画幅可显示更多。") }
      }
      Button("恢复默认样式") {
       settings.style = SubtitleStyle(); settings.display = .bilingual; settings.pipShape = .classic; saved = ""
      }.buttonStyle(DualQuietButtonStyle()).frame(maxWidth: .infinity)
     }.padding(.horizontal, DualTheme.margin).padding(.bottom, 24)
    }
   }.background(DualTheme.background).navigationTitle("悬浮窗样式").navigationBarTitleDisplayMode(.inline)
    .toolbar { Button("完成") { dismiss() } }
  }.preferredColorScheme(.dark).tint(DualTheme.text)
 }

 private func aspect(_ shape: PiPShape) -> Double {
  var copy = settings; copy.pipShape = shape
  return CaptionCanvas.aspect(for: copy)
 }

 private func lane(_ name: String, original: Bool) -> some View {
  let size = Binding<Double>(get: {
   original ? CaptionTypography.natural(settings).secondaryPoints / 0.75 : settings.style.fontSize
  }, set: { value in
   if original { settings.style.originalSize = value }
   else {
    if settings.style.originalSize == nil { settings.style.originalSize = CaptionTypography.natural(settings).secondaryPoints / 0.75 }
    settings.style.fontSize = value
   }
  })
  let weight = Binding<CaptionWeight>(get: {
   original ? (settings.style.originalWeight ?? (settings.display == .originalOnly ? .semibold : .medium)) : (settings.style.translationWeight ?? .semibold)
  }, set: { value in
   if original { settings.style.originalWeight = value } else { settings.style.translationWeight = value }
  })
  return SectionCard {
   HStack {
    Text("\(name) \(Int(size.wrappedValue.rounded()))").monospacedDigit()
    Slider(value: size, in: original ? 14...48 : SubtitleStyle.fontRange, step: 1)
     .accessibilityLabel(name + "字号")
   }.padding(14)
   DualDivider()
   DualRow(title: name + "颜色") {
    Picker(name + "颜色", selection: original ? $settings.style.originalColor : $settings.style.translationColor) {
     ForEach(CaptionColor.allCases) { Text($0.title).tag($0) }
    }
   }
   Picker(name + "字重", selection: weight) {
    ForEach(CaptionWeight.allCases, id: \.self) { Text($0.rawValue).tag($0) }
   }.pickerStyle(.segmented).padding(12)
  }
 }
}

private struct CaptionExample: View {
 let settings: AppSettings
 @State private var renderer = CaptionRenderer()
 @State private var context = CIContext()
 @State private var image: CGImage?
 var body: some View {
  ZStack {
   if let image {
    Image(decorative: image, scale: 1).resizable().scaledToFit()
     .clipShape(RoundedRectangle(cornerRadius: 12))
     .overlay(RoundedRectangle(cornerRadius: 12).stroke(DualTheme.divider))
   }
  }.frame(maxWidth: .infinity, maxHeight: .infinity).padding(.horizontal, 16)
   .onChange(of: settings, initial: true) {
    renderer.screenScale = 2
    if let buffer = renderer.render(.init(original: "The best way to learn is to listen.", translated: "最好的学习方式是倾听。",
                                           notice: "", settings: settings)) {
     let frame = CIImage(cvPixelBuffer: buffer)
     image = context.createCGImage(frame, from: frame.extent)
    }
   }
 }
}
