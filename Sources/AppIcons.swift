import CoreText
import Foundation
import SwiftUI

enum IconFont {
  case iconfont
  case remixicon
}

struct IconGlyph {
  let font: IconFont
  let scalar: String

  // 来自 AlgerMusicPlayer iconfont.ttf
  static let prev = IconGlyph(font: .iconfont, scalar: "\u{e6ac}")
  static let play = IconGlyph(font: .iconfont, scalar: "\u{e6aa}")
  static let pause = IconGlyph(font: .iconfont, scalar: "\u{e600}")
  static let next = IconGlyph(font: .iconfont, scalar: "\u{e6a9}")
  static let list = IconGlyph(font: .iconfont, scalar: "\u{e603}")

  // 来自 AlgerMusicPlayer remixicon.ttf
  static let heartFill = IconGlyph(font: .remixicon, scalar: "\u{ee0a}")
  static let heartLine = IconGlyph(font: .remixicon, scalar: "\u{ee0b}")
  static let delete = IconGlyph(font: .remixicon, scalar: "\u{ec2a}")
  static let close = IconGlyph(font: .remixicon, scalar: "\u{eb99}")
  static let closeCircle = IconGlyph(font: .remixicon, scalar: "\u{eb96}")
  static let search = IconGlyph(font: .remixicon, scalar: "\u{f0d1}")
  static let repeatAll = IconGlyph(font: .remixicon, scalar: "\u{f072}")
  static let repeatOne = IconGlyph(font: .remixicon, scalar: "\u{f076}")
  static let shuffle = IconGlyph(font: .remixicon, scalar: "\u{f124}")
  static let user = IconGlyph(font: .remixicon, scalar: "\u{f256}")
  static let userFill = IconGlyph(font: .remixicon, scalar: "\u{f255}")
  static let music = IconGlyph(font: .remixicon, scalar: "\u{ef83}")
}

@MainActor
enum IconFontRegistry {
  private(set) static var iconfontName: String = "iconfont"
  private(set) static var remixiconName: String = "remixicon"

  static func registerBundledFonts() {
    if let name = registerFont(resource: "iconfont") {
      iconfontName = name
    }
    if let name = registerFont(resource: "remixicon") {
      remixiconName = name
    }
  }

  private static func registerFont(resource: String) -> String? {
    guard let url = Bundle.main.url(forResource: resource, withExtension: "ttf") else { return nil }
    CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
    guard let descs = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor],
          let first = descs.first,
          let name = CTFontDescriptorCopyAttribute(first, kCTFontNameAttribute) as? String else {
      return nil
    }
    return name
  }

  static func fontName(for font: IconFont) -> String {
    switch font {
    case .iconfont: return iconfontName
    case .remixicon: return remixiconName
    }
  }
}

struct AppIcon: View {
  let glyph: IconGlyph
  var size: CGFloat = 16

  var body: some View {
    Text(glyph.scalar)
      .font(.custom(IconFontRegistry.fontName(for: glyph.font), size: size))
  }
}
