import Foundation
import PDFKit
#if os(iOS)
import UIKit
private typealias AnnotationColor = UIColor
private typealias AnnotationPath = UIBezierPath
private typealias AnnotationFont = UIFont
#else
import AppKit
private typealias AnnotationColor = NSColor
private typealias AnnotationPath = NSBezierPath
private typealias AnnotationFont = NSFont
#endif

/// Converts between the engine's MediaBox-relative coordinates and PDFKit page space.
enum PdfAnnotationEditing {
  struct Failure: Error {
    let code: String
    let message: String
  }

  private static let subtypes: [String: String] = [
    "text": "Text", "link": "Link", "freeText": "FreeText", "line": "Line",
    "square": "Square", "circle": "Circle", "polygon": "Polygon", "polyLine": "PolyLine",
    "highlight": "Highlight", "underline": "Underline", "squiggly": "Squiggly", "strikeOut": "StrikeOut",
    "stamp": "Stamp", "caret": "Caret", "ink": "Ink", "popup": "Popup", "fileAttachment": "FileAttachment",
    "sound": "Sound", "movie": "Movie", "widget": "Widget", "screen": "Screen", "printerMark": "PrinterMark",
    "trapNet": "TrapNet", "watermark": "Watermark", "threeD": "3D", "richMedia": "RichMedia",
    "xfaWidget": "XFAWidget", "redact": "Redact"
  ]
  private static let editable: Set<String> = ["text", "freeText", "square", "circle", "highlight", "underline", "strikeOut", "ink"]
  private static let metadata = ["title": "/T", "content": "/Contents", "subject": "/Subj",
                                 "modificationDate": "/M", "creationDate": "/CreationDate"]

  static func subtype(_ annotation: PDFAnnotation) -> String {
    let name = (annotation.type ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    return subtypes.first { $0.value == name }?.key ?? "unknown"
  }

  static func read(_ annotation: PDFAnnotation, index: Int, page: PDFPage) -> [String: Any] {
    let origin = page.bounds(for: .mediaBox).origin
    let bounds = annotation.bounds
    let kind = subtype(annotation)
    var result: [String: Any] = [
      "index": index, "subtype": kind, "rect": rectArray(bounds, origin: origin),
      "flags": (annotation.value(forAnnotationKey: .flags) as? NSNumber)?.intValue ?? 0,
      "borderWidth": annotation.border?.lineWidth ?? (kind == "freeText" ? 0 : 1)
    ]
    if let nm = annotation.value(forAnnotationKey: PDFAnnotationKey(rawValue: "/NM")) as? String, !nm.isEmpty {
      result["name"] = nm
    }
    if kind == "freeText" {
      if annotation.value(forAnnotationKey: .color) != nil {
        let bg = argb(annotation.color)
        if ((bg >> 24) & 255) > 0 { result["interiorColor"] = bg }
      }
      if let font = annotation.font {
        result["fontSize"] = Double(font.pointSize)
        result["fontFace"] = font.fontName
      }
      if let fontColor = annotation.fontColor {
        result["textColor"] = argb(fontColor)
      }
      switch annotation.alignment {
      case .center: result["textAlign"] = "center"
      case .right: result["textAlign"] = "right"
      default: result["textAlign"] = "left"
      }
      result["textVerticalAlign"] = "top"
    } else {
      if annotation.value(forAnnotationKey: .color) != nil { result["color"] = argb(annotation.color) }
      if annotation.value(forAnnotationKey: .interiorColor) != nil, let color = annotation.interiorColor {
        result["interiorColor"] = argb(color)
      }
    }
    for (field, key) in metadata {
      let value = annotation.value(forAnnotationKey: PDFAnnotationKey(rawValue: key))
      if let string = value as? String { result[field] = string }
      else if let date = value as? Date {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "'D:'yyyyMMddHHmmss'Z'"
        result[field] = formatter.string(from: date)
      }
    }
    if let name = annotation.value(forAnnotationKey: .iconName) as? String {
      result["iconName"] = name.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }
    if let points = annotation.quadrilateralPoints {
      let points = points.map { pointValue($0) }
      result["rects"] = stride(from: 0, to: points.count - points.count % 4, by: 4).map { i in
        let quad = Array(points[i..<i + 4])
        let xs = quad.map { $0.x + bounds.minX - origin.x }
        let ys = quad.map { $0.y + bounds.minY - origin.y }
        return [xs.min()!, ys.max()!, xs.max()!, ys.min()!].map { Double($0) }
      }
    }
    if let paths = annotation.paths {
      result["strokes"] = paths.map { path in
        pathPoints(path).map { [Double($0.x + bounds.minX - origin.x), Double($0.y + bounds.minY - origin.y)] }
      }
    }
    return result
  }

  static func write(_ raw: [String: Any], page: PDFPage, index: Int? = nil, allowSubtypeChange: Bool = false) throws -> [String: Any] {
    guard let kind = raw["subtype"] as? String, editable.contains(kind), let name = subtypes[kind] else {
      throw Failure(code: "annotation-unsupported", message: "Unsupported annotation subtype.")
    }
    if raw["subject"] as? String != nil || raw["creationDate"] as? String != nil {
      throw Failure(code: "annotation-unsupported", message: "PDFKit does not preserve subject or creationDate when saving.")
    }
    for field in ["color", "interiorColor", "textColor"] {
      if let color = raw[field] as? NSNumber, color.uint32Value >> 24 != 255 {
        throw Failure(code: "annotation-unsupported", message: "PDFKit does not preserve annotation color opacity when saving.")
      }
    }
    let old: PDFAnnotation?
    if let index = index {
      guard page.annotations.indices.contains(index) else {
        throw Failure(code: "annotation-index", message: "Annotation index is out of range.")
      }
      old = page.annotations[index]
      if !allowSubtypeChange {
        guard subtype(old!) == kind else {
          throw Failure(code: "annotation-argument", message: "Annotation subtypes must match.")
        }
      }
    } else { old = nil }
    let origin = page.bounds(for: .mediaBox).origin
    let bounds = try rect(raw["rect"], origin: origin)
    // Build and validate the replacement before touching the existing page. Preserve
    // unmodeled keys on in-place update, but discard the old appearance so PDFKit regenerates it.
    var properties: [AnyHashable: Any] = allowSubtypeChange ? [:] : (old?.annotationKeyValues ?? [:])
    for key in ["/AP", "/AS", "/Rect", "/C", "/CA", "/IC", "/BS", "/Border", "/QuadPoints", "/InkList", "/Name", "/DA", "/Q"] + Array(metadata.values) {
      properties.removeValue(forKey: key)
    }
    let annotation = PDFAnnotation(bounds: bounds, forType: PDFAnnotationSubtype(rawValue: name), withProperties: properties)
    if let nm = raw["name"] as? String, !nm.isEmpty {
      annotation.setValue(nm, forAnnotationKey: PDFAnnotationKey(rawValue: "/NM"))
    }
    annotation.setValue(raw["flags"] as? Int ?? 4, forAnnotationKey: .flags)
    for (field, key) in metadata {
      let annotationKey = PDFAnnotationKey(rawValue: key)
      if let value = raw[field] as? String { annotation.setValue(value, forAnnotationKey: annotationKey) }
      else { annotation.removeValue(forAnnotationKey: annotationKey) }
    }
    if let seconds = raw["modificationDateSeconds"] as? NSNumber {
      annotation.modificationDate = Date(timeIntervalSince1970: seconds.doubleValue)
    } else {
      annotation.modificationDate = nil
    }
    if kind == "freeText" {
      let fontSize = (raw["fontSize"] as? NSNumber)?.doubleValue ?? 12
      guard fontSize.isFinite && fontSize > 0 else {
        throw Failure(code: "annotation-argument", message: "Invalid font size.")
      }
      let width = (raw["borderWidth"] as? NSNumber)?.doubleValue ?? 0
      guard width.isFinite && width >= 0 else {
        throw Failure(code: "annotation-argument", message: "Invalid border width.")
      }
      let fontFace = raw["fontFace"] as? String
      if let fontFace = fontFace, !fontFace.isEmpty, let named = AnnotationFont(name: fontFace, size: CGFloat(fontSize)) {
        annotation.font = named
      } else {
        annotation.font = AnnotationFont.systemFont(ofSize: CGFloat(fontSize))
      }
      let textColorValue = (raw["textColor"] as? NSNumber)?.uint32Value ?? 0xFF000000
      annotation.fontColor = makeColor(textColorValue)
      switch raw["textAlign"] as? String {
      case "center": annotation.alignment = .center
      case "right": annotation.alignment = .right
      default: annotation.alignment = .left
      }
      if let bg = raw["interiorColor"] as? NSNumber {
        annotation.color = makeColor(bg.uint32Value)
      } else {
        annotation.color = AnnotationColor.clear
      }
      let border = PDFBorder()
      border.lineWidth = width
      annotation.border = border
    } else {
      if let color = raw["color"] as? NSNumber { annotation.color = makeColor(color.uint32Value) }
      else { annotation.removeValue(forAnnotationKey: .color) }
    }
    if kind == "square" || kind == "circle" || kind == "ink" {
      let width = (raw["borderWidth"] as? NSNumber)?.doubleValue ?? 1
      guard width.isFinite && width >= 0 else { throw Failure(code: "annotation-argument", message: "Invalid border width.") }
      let border = PDFBorder()
      border.lineWidth = width
      annotation.border = border
      if let color = raw["interiorColor"] as? NSNumber { annotation.interiorColor = makeColor(color.uint32Value) }
    }
    if kind == "text", let icon = raw["iconName"] as? String {
      annotation.setValue(icon, forAnnotationKey: .iconName)
    }
    if ["highlight", "underline", "squiggly", "strikeOut"].contains(kind) {
      guard let rects = raw["rects"] as? [Any], !rects.isEmpty else {
        throw Failure(code: "annotation-argument", message: "Markup requires at least one rectangle.")
      }
      annotation.quadrilateralPoints = try rects.flatMap { value -> [NSValue] in
        let r = try rect(value, origin: origin).offsetBy(dx: -bounds.minX, dy: -bounds.minY)
        return [CGPoint(x: r.minX, y: r.maxY), CGPoint(x: r.maxX, y: r.maxY),
                CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY)].map { pointObject($0) }
      }
    }
    if kind == "ink" {
      guard let strokes = raw["strokes"] as? [[[NSNumber]]], !strokes.isEmpty, strokes.allSatisfy({ !$0.isEmpty }) else {
        throw Failure(code: "annotation-argument", message: "Ink requires nonempty strokes.")
      }
      for stroke in strokes {
        let path = AnnotationPath()
        for (i, pair) in stroke.enumerated() {
          guard pair.count == 2, pair.allSatisfy({ $0.doubleValue.isFinite }) else {
            throw Failure(code: "annotation-argument", message: "Invalid ink point.")
          }
          let point = CGPoint(x: pair[0].doubleValue + origin.x - bounds.minX,
                              y: pair[1].doubleValue + origin.y - bounds.minY)
          if i == 0 { path.move(to: point) }
          else {
            #if os(iOS)
            path.addLine(to: point)
            #else
            path.line(to: point)
            #endif
          }
        }
        annotation.add(path)
      }
    }
    let resultIndex: Int
    if let index = index, let old = old {
      // PDFPage only provides append/remove. Reattach the tail to preserve indices
      // and drawing order without modifying the other annotations themselves.
      let tail = Array(page.annotations.dropFirst(index + 1))
      for item in tail { page.removeAnnotation(item) }
      page.removeAnnotation(old)
      page.addAnnotation(annotation)
      for item in tail { page.addAnnotation(item) }
      resultIndex = index
    } else {
      resultIndex = page.annotations.count
      page.addAnnotation(annotation)
    }
    return read(annotation, index: resultIndex, page: page)
  }

  private static func pathPoints(_ path: AnnotationPath) -> [CGPoint] {
    #if os(iOS)
    let cgPath = path.cgPath
    #else
    let cgPath = CGMutablePath()
    var points = [CGPoint](repeating: .zero, count: 3)
    for i in 0..<path.elementCount {
      switch path.element(at: i, associatedPoints: &points) {
      case .moveTo: cgPath.move(to: points[0])
      case .lineTo: cgPath.addLine(to: points[0])
      case .curveTo: cgPath.addCurve(to: points[2], control1: points[0], control2: points[1])
      case .closePath: cgPath.closeSubpath()
      default: break
      }
    }
    #endif
    var result: [CGPoint] = []
    cgPath.applyWithBlock { pointer in
      let e = pointer.pointee
      switch e.type {
      case .moveToPoint, .addLineToPoint: result.append(e.points[0])
      case .addQuadCurveToPoint, .addCurveToPoint:
        let start = result.last ?? .zero
        for step in 1...16 {
          let t = CGFloat(step) / 16, u = 1 - t
          let point: CGPoint
          if e.type == .addQuadCurveToPoint {
            point = CGPoint(x: u*u*start.x + 2*u*t*e.points[0].x + t*t*e.points[1].x,
                            y: u*u*start.y + 2*u*t*e.points[0].y + t*t*e.points[1].y)
          } else {
            point = CGPoint(x: u*u*u*start.x + 3*u*u*t*e.points[0].x + 3*u*t*t*e.points[1].x + t*t*t*e.points[2].x,
                            y: u*u*u*start.y + 3*u*u*t*e.points[0].y + 3*u*t*t*e.points[1].y + t*t*t*e.points[2].y)
          }
          result.append(point)
        }
      case .closeSubpath: if let first = result.first { result.append(first) }
      @unknown default: break
      }
    }
    return result
  }

  private static func rect(_ value: Any?, origin: CGPoint) throws -> CGRect {
    guard let values = value as? [NSNumber], values.count == 4,
          values.allSatisfy({ $0.doubleValue.isFinite }) else {
      throw Failure(code: "annotation-argument", message: "Invalid annotation rectangle.")
    }
    let r = values.map { $0.doubleValue }
    guard r[2] >= r[0], r[1] >= r[3] else {
      throw Failure(code: "annotation-argument", message: "Inverted annotation rectangle.")
    }
    return CGRect(x: r[0] + origin.x, y: r[3] + origin.y, width: r[2] - r[0], height: r[1] - r[3])
  }

  private static func rectArray(_ rect: CGRect, origin: CGPoint) -> [Double] {
    [rect.minX - origin.x, rect.maxY - origin.y, rect.maxX - origin.x, rect.minY - origin.y]
  }

  private static func makeColor(_ value: UInt32) -> AnnotationColor {
    AnnotationColor(red: CGFloat((value >> 16) & 255) / 255, green: CGFloat((value >> 8) & 255) / 255,
                    blue: CGFloat(value & 255) / 255, alpha: CGFloat(value >> 24) / 255)
  }

  private static func argb(_ color: AnnotationColor) -> Int64 {
    #if os(iOS)
    let rgb = color
    #else
    let rgb = color.usingColorSpace(.deviceRGB) ?? color
    #endif
    var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
    rgb.getRed(&r, green: &g, blue: &b, alpha: &a)
    let ai = Int64(Int(a * 255 + 0.5)) << 24
    let ri = Int64(Int(r * 255 + 0.5)) << 16
    let gi = Int64(Int(g * 255 + 0.5)) << 8
    let bi = Int64(Int(b * 255 + 0.5))
    return ai | ri | gi | bi
  }

  private static func pointObject(_ point: CGPoint) -> NSValue {
    #if os(iOS)
    return NSValue(cgPoint: point)
    #else
    return NSValue(point: point)
    #endif
  }

  private static func pointValue(_ value: NSValue) -> CGPoint {
    #if os(iOS)
    return value.cgPointValue
    #else
    return value.pointValue
    #endif
  }
}
