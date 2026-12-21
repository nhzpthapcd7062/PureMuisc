import SwiftUI

enum IconGlyph {
  case prev
  case play
  case pause
  case next
  case list
  case heartFill
  case heartLine
  case delete
  case close
  case closeCircle
  case search
  case repeatAll
  case repeatOne
  case shuffle
  case user
  case userFill
  case music
}

@MainActor
enum IconFontRegistry {
  static func registerBundledFonts() {}
}

/// Pure geometric 1:1 vector icon set aligned with Style B (precision hardware aesthetic).
/// Every glyph renders strictly inside a square `size × size` bounding box with uniform optical stroke.
struct AppIcon: View {
  let glyph: IconGlyph
  var size: CGFloat = 16

  var body: some View {
    Canvas { context, canvasSize in
      let s = min(canvasSize.width, canvasSize.height)
      let pad = s * 0.14
      let w = s - pad * 2
      let h = w
      let x0 = (canvasSize.width - w) / 2
      let y0 = (canvasSize.height - h) / 2
      let strokeW = max(1.25, s * 0.085)
      let strokeStyle = StrokeStyle(lineWidth: strokeW, lineCap: .round, lineJoin: .round)
      let fg = GraphicsContext.Shading.foreground

      func pt(_ nx: CGFloat, _ ny: CGFloat) -> CGPoint {
        CGPoint(x: x0 + nx * w, y: y0 + ny * h)
      }

      switch glyph {
      case .prev:
        var bar = Path()
        bar.addRoundedRect(
          in: CGRect(x: x0 + 0.08 * w, y: y0 + 0.14 * h, width: max(strokeW, 0.13 * w), height: 0.72 * h),
          cornerSize: CGSize(width: 0.065 * w, height: 0.065 * w)
        )
        context.fill(bar, with: fg)

        var tri = Path()
        tri.move(to: pt(0.32, 0.50))
        tri.addLine(to: pt(0.86, 0.16))
        tri.addLine(to: pt(0.86, 0.84))
        tri.closeSubpath()
        context.fill(tri, with: fg)
        context.stroke(tri, with: fg, style: StrokeStyle(lineWidth: max(0.8, s * 0.06), lineCap: .round, lineJoin: .round))

      case .next:
        var tri = Path()
        tri.move(to: pt(0.68, 0.50))
        tri.addLine(to: pt(0.14, 0.16))
        tri.addLine(to: pt(0.14, 0.84))
        tri.closeSubpath()
        context.fill(tri, with: fg)
        context.stroke(tri, with: fg, style: StrokeStyle(lineWidth: max(0.8, s * 0.06), lineCap: .round, lineJoin: .round))

        var bar = Path()
        let bw = max(strokeW, 0.13 * w)
        bar.addRoundedRect(
          in: CGRect(x: x0 + 0.92 * w - bw, y: y0 + 0.14 * h, width: bw, height: 0.72 * h),
          cornerSize: CGSize(width: bw / 2, height: bw / 2)
        )
        context.fill(bar, with: fg)

      case .play:
        var tri = Path()
        tri.move(to: pt(0.22, 0.13))
        tri.addLine(to: pt(0.84, 0.50))
        tri.addLine(to: pt(0.22, 0.87))
        tri.closeSubpath()
        context.fill(tri, with: fg)
        context.stroke(tri, with: fg, style: StrokeStyle(lineWidth: max(1.0, s * 0.08), lineCap: .round, lineJoin: .round))

      case .pause:
        let bw = max(strokeW * 1.15, 0.22 * w)
        let bh = 0.72 * h
        let ry = y0 + 0.14 * h
        var left = Path()
        left.addRoundedRect(in: CGRect(x: x0 + 0.18 * w, y: ry, width: bw, height: bh), cornerSize: CGSize(width: bw * 0.42, height: bw * 0.42))
        var right = Path()
        right.addRoundedRect(in: CGRect(x: x0 + 0.82 * w - bw, y: ry, width: bw, height: bh), cornerSize: CGSize(width: bw * 0.42, height: bw * 0.42))
        context.fill(left, with: fg)
        context.fill(right, with: fg)

      case .list:
        var p = Path()
        for ny: CGFloat in [0.22, 0.50, 0.78] {
          p.move(to: pt(0.10, ny))
          p.addLine(to: pt(0.90, ny))
        }
        context.stroke(p, with: fg, style: strokeStyle)

      case .heartFill, .heartLine:
        var heart = Path()
        heart.move(to: pt(0.50, 0.86))
        heart.addCurve(to: pt(0.06, 0.34), control1: pt(0.22, 0.67), control2: pt(0.06, 0.51))
        heart.addCurve(to: pt(0.50, 0.25), control1: pt(0.06, 0.11), control2: pt(0.36, 0.06))
        heart.addCurve(to: pt(0.94, 0.34), control1: pt(0.64, 0.06), control2: pt(0.94, 0.11))
        heart.addCurve(to: pt(0.50, 0.86), control1: pt(0.94, 0.51), control2: pt(0.78, 0.67))
        heart.closeSubpath()
        if glyph == .heartFill {
          context.fill(heart, with: fg)
          context.stroke(heart, with: fg, style: StrokeStyle(lineWidth: max(0.5, s * 0.03), lineJoin: .round))
        } else {
          context.stroke(heart, with: fg, style: strokeStyle)
        }

      case .delete:
        var p = Path()
        p.move(to: pt(0.12, 0.24))
        p.addLine(to: pt(0.88, 0.24))
        p.move(to: pt(0.36, 0.24))
        p.addLine(to: pt(0.36, 0.13))
        p.addLine(to: pt(0.64, 0.13))
        p.addLine(to: pt(0.64, 0.24))
        p.move(to: pt(0.22, 0.24))
        p.addLine(to: pt(0.26, 0.84))
        p.addQuadCurve(to: pt(0.34, 0.90), control: pt(0.27, 0.90))
        p.addLine(to: pt(0.66, 0.90))
        p.addQuadCurve(to: pt(0.74, 0.84), control: pt(0.73, 0.90))
        p.addLine(to: pt(0.78, 0.24))
        p.move(to: pt(0.42, 0.42))
        p.addLine(to: pt(0.43, 0.72))
        p.move(to: pt(0.58, 0.42))
        p.addLine(to: pt(0.57, 0.72))
        context.stroke(p, with: fg, style: strokeStyle)

      case .close:
        var p = Path()
        p.move(to: pt(0.20, 0.20))
        p.addLine(to: pt(0.80, 0.80))
        p.move(to: pt(0.80, 0.20))
        p.addLine(to: pt(0.20, 0.80))
        context.stroke(p, with: fg, style: strokeStyle)

      case .closeCircle:
        var circle = Path()
        circle.addEllipse(in: CGRect(x: x0 + 0.06 * w, y: y0 + 0.06 * h, width: 0.88 * w, height: 0.88 * h))
        context.stroke(circle, with: fg, style: strokeStyle)
        var x = Path()
        x.move(to: pt(0.34, 0.34))
        x.addLine(to: pt(0.66, 0.66))
        x.move(to: pt(0.66, 0.34))
        x.addLine(to: pt(0.34, 0.66))
        context.stroke(x, with: fg, style: StrokeStyle(lineWidth: strokeW * 0.92, lineCap: .round))

      case .search:
        var p = Path()
        p.addEllipse(in: CGRect(x: x0 + 0.08 * w, y: y0 + 0.08 * h, width: 0.60 * w, height: 0.60 * h))
        p.move(to: pt(0.60, 0.60))
        p.addLine(to: pt(0.90, 0.90))
        context.stroke(p, with: fg, style: strokeStyle)

      case .repeatAll, .repeatOne:
        var p = Path()
        p.move(to: pt(0.10, 0.44))
        p.addLine(to: pt(0.10, 0.36))
        p.addQuadCurve(to: pt(0.26, 0.20), control: pt(0.10, 0.20))
        p.addLine(to: pt(0.86, 0.20))
        p.move(to: pt(0.71, 0.06))
        p.addLine(to: pt(0.88, 0.20))
        p.addLine(to: pt(0.71, 0.34))

        p.move(to: pt(0.90, 0.56))
        p.addLine(to: pt(0.90, 0.64))
        p.addQuadCurve(to: pt(0.74, 0.80), control: pt(0.90, 0.80))
        p.addLine(to: pt(0.14, 0.80))
        p.move(to: pt(0.29, 0.66))
        p.addLine(to: pt(0.12, 0.80))
        p.addLine(to: pt(0.29, 0.94))
        context.stroke(p, with: fg, style: strokeStyle)

        if glyph == .repeatOne {
          var one = Path()
          one.move(to: pt(0.45, 0.42))
          one.addLine(to: pt(0.51, 0.36))
          one.addLine(to: pt(0.51, 0.64))
          context.stroke(one, with: fg, style: StrokeStyle(lineWidth: strokeW * 0.9, lineCap: .round, lineJoin: .round))
        }

      case .shuffle:
        var p = Path()
        p.move(to: pt(0.08, 0.26))
        p.addLine(to: pt(0.30, 0.26))
        p.addLine(to: pt(0.68, 0.74))
        p.addLine(to: pt(0.90, 0.74))

        p.move(to: pt(0.08, 0.74))
        p.addLine(to: pt(0.30, 0.74))
        p.addLine(to: pt(0.68, 0.26))
        p.addLine(to: pt(0.90, 0.26))

        p.move(to: pt(0.77, 0.13))
        p.addLine(to: pt(0.91, 0.26))
        p.addLine(to: pt(0.77, 0.39))

        p.move(to: pt(0.77, 0.61))
        p.addLine(to: pt(0.91, 0.74))
        p.addLine(to: pt(0.77, 0.87))
        context.stroke(p, with: fg, style: strokeStyle)

      case .user, .userFill:
        var head = Path()
        head.addEllipse(in: CGRect(x: x0 + 0.30 * w, y: y0 + 0.08 * h, width: 0.40 * w, height: 0.40 * h))
        var body = Path()
        body.move(to: pt(0.14, 0.90))
        body.addQuadCurve(to: pt(0.50, 0.56), control: pt(0.14, 0.56))
        body.addQuadCurve(to: pt(0.86, 0.90), control: pt(0.86, 0.56))
        if glyph == .userFill {
          body.closeSubpath()
          context.fill(head, with: fg)
          context.fill(body, with: fg)
        } else {
          context.stroke(head, with: fg, style: strokeStyle)
          context.stroke(body, with: fg, style: strokeStyle)
        }

      case .music:
        // Style B inspired precision vinyl disc glyph
        var outer = Path()
        outer.addEllipse(in: CGRect(x: x0 + 0.06 * w, y: y0 + 0.06 * h, width: 0.88 * w, height: 0.88 * h))
        context.stroke(outer, with: fg, style: strokeStyle)

        var groove = Path()
        groove.addArc(center: pt(0.50, 0.50), radius: 0.28 * w, startAngle: .degrees(-145), endAngle: .degrees(-55), clockwise: false)
        groove.move(to: pt(0.50 + 0.28 * cos(35 * .pi / 180), 0.50 + 0.28 * sin(35 * .pi / 180)))
        groove.addArc(center: pt(0.50, 0.50), radius: 0.28 * w, startAngle: .degrees(35), endAngle: .degrees(125), clockwise: false)
        context.stroke(groove, with: fg, style: StrokeStyle(lineWidth: max(0.9, strokeW * 0.65), lineCap: .round))

        var center = Path()
        center.addEllipse(in: CGRect(x: x0 + 0.37 * w, y: y0 + 0.37 * h, width: 0.26 * w, height: 0.26 * h))
        context.stroke(center, with: fg, style: StrokeStyle(lineWidth: max(1.0, strokeW * 0.82)))
      }
    }
    .frame(width: size, height: size)
    .aspectRatio(1, contentMode: .fit)
  }
}
