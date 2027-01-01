import Foundation
import PDFKit

/// Inspects and edits interactive AcroForm widget annotations using Apple's PDFKit.
enum PdfFormEditing {
  struct Failure: Error {
    let code: String
    let message: String
  }

  private static let flagReadOnly = 1 << 0
  private static let flagTextMultiline = 1 << 12
  private static let flagTextPassword = 1 << 13
  private static let flagButtonNoToggleToOff = 1 << 14
  private static let flagButtonRadio = 1 << 15
  private static let flagButtonPushbutton = 1 << 16
  private static let flagChoiceCombo = 1 << 17
  private static let flagChoiceEdit = 1 << 18
  private static let flagChoiceMultiSelect = 1 << 21
  private static let flagTextComb = 1 << 24

  static func formType(_ document: PDFDocument) -> String {
    guard let cgDoc = document.documentRef, let catalog = cgDoc.catalog else {
      return "none"
    }
    var acroForm: CGPDFDictionaryRef?
    guard CGPDFDictionaryGetDictionary(catalog, "AcroForm", &acroForm), let dict = acroForm else {
      return "none"
    }
    var xfaObj: CGPDFObjectRef?
    if CGPDFDictionaryGetObject(dict, "XFA", &xfaObj) {
      var fieldsArray: CGPDFArrayRef?
      if CGPDFDictionaryGetArray(dict, "Fields", &fieldsArray),
         let fields = fieldsArray, CGPDFArrayGetCount(fields) > 0 {
        return "xfaForeground"
      }
      return "xfaFull"
    }
    return "acroForm"
  }

  static func loadFields(page: PDFPage) -> [[String: Any]] {
    var result: [[String: Any]] = []
    for (index, annotation) in page.annotations.enumerated() {
      guard isWidget(annotation) else { continue }
      result.append(read(annotation, index: index, page: page))
    }
    return result
  }

  static func read(_ annotation: PDFAnnotation, index: Int, page: PDFPage) -> [String: Any] {
    let origin = page.bounds(for: .mediaBox).origin
    let bounds = annotation.bounds
    let rect: [Double] = [
      Double(bounds.minX - origin.x),
      Double(bounds.maxY - origin.y),
      Double(bounds.maxX - origin.x),
      Double(bounds.minY - origin.y)
    ]
    let flags = resolvedFlags(annotation)
    let type = fieldType(annotation, flags: flags)
    let name = annotation.fieldName ?? ""
    let (controlIndex, controlCount) = controlMetrics(for: annotation, on: page)

    var result: [String: Any] = [
      "annotationIndex": index,
      "type": type,
      "name": name,
      "rect": rect,
      "flags": flags,
      "annotationFlags": (annotation.value(forAnnotationKey: .flags) as? NSNumber)?.intValue ?? 0,
      "controlIndex": controlIndex,
      "controlCount": controlCount
    ]
    if let alt = annotation.value(forAnnotationKey: PDFAnnotationKey(rawValue: "/TU")) as? String, !alt.isEmpty {
      result["alternateName"] = alt
    }
    if let actions = additionalActionScripts(annotation) {
      result["actions"] = actions
    }

    switch type {
    case "textField":
      result["value"] = annotation.widgetStringValue ?? ""
    case "checkBox", "radioButton":
      result["isChecked"] = annotation.buttonWidgetState == .onState
      let stateStr = annotation.buttonWidgetStateString
      if !stateStr.isEmpty && stateStr != "Off" {
        result["exportValue"] = stateStr
      }
    case "comboBox", "listBox":
      let choices = annotation.choices ?? []
      let exportValues = annotation.values ?? []
      let selectedSet = selectedChoiceValues(for: annotation)
      var options: [[String: Any]] = []
      var selectedIndices: [Int] = []
      for (i, label) in choices.enumerated() {
        let exportVal = i < exportValues.count ? exportValues[i] : label
        let isSel = selectedSet.contains(label) || selectedSet.contains(exportVal)
        options.append(["index": i, "label": label, "isSelected": isSel])
        if isSel { selectedIndices.append(i) }
      }
      result["options"] = options
      result["selectedIndices"] = selectedIndices
      if type == "comboBox", let value = annotation.widgetStringValue {
        result["value"] = value
      }
    default:
      break
    }

    return result
  }

  static func write(_ raw: [String: Any], page: PDFPage) throws -> [String: Any] {
    guard let index = raw["annotationIndex"] as? Int else {
      throw Failure(code: "form-index", message: "Missing annotation index.")
    }
    let annotations = page.annotations
    guard annotations.indices.contains(index) else {
      throw Failure(code: "form-index", message: "Annotation index \(index) is out of range (0..<\(annotations.count)).")
    }
    let annotation = annotations[index]
    guard isWidget(annotation) else {
      throw Failure(code: "form-argument", message: "Annotation at index \(index) is not a form widget.")
    }
    let flags = resolvedFlags(annotation)
    let actualType = fieldType(annotation, flags: flags)
    guard let requestedType = raw["type"] as? String else {
      throw Failure(code: "form-argument", message: "Missing form field type.")
    }
    guard actualType == requestedType else {
      throw Failure(code: "form-argument", message: "Form field type mismatch at index \(index): expected \(actualType), got \(requestedType).")
    }
    let ignoreReadOnly = (raw["ignoreReadOnly"] as? Bool) ?? false
    if !ignoreReadOnly && (flags & flagReadOnly) != 0 {
      throw Failure(code: "form-readonly", message: "Form field at index \(index) is read-only.")
    }

    switch actualType {
    case "textField":
      let text = raw["value"] as? String ?? ""
      annotation.widgetStringValue = text
    case "checkBox":
      let checked = (raw["isChecked"] as? Bool) ?? false
      annotation.buttonWidgetState = checked ? .onState : .offState
    case "radioButton":
      let checked = (raw["isChecked"] as? Bool) ?? false
      if checked {
        let groupName = annotation.fieldName ?? ""
        if !groupName.isEmpty {
          for other in annotations where other !== annotation && isWidget(other) {
            if other.widgetFieldType == .button && other.widgetControlType == .radioButtonControl && other.fieldName == groupName {
              other.buttonWidgetState = .offState
            }
          }
        }
        annotation.buttonWidgetState = .onState
      } else {
        annotation.buttonWidgetState = .offState
      }
    case "comboBox":
      let choices = annotation.choices ?? []
      let exportValues = annotation.values ?? []
      let selectedIndices = (raw["selectedIndices"] as? [NSNumber])?.map { $0.intValue } ?? []
      if selectedIndices.count > 1 {
        throw Failure(code: "form-argument", message: "Combo box supports at most one selected index.")
      }
      if let target = selectedIndices.first {
        guard choices.indices.contains(target) else {
          throw Failure(code: "form-index", message: "Combo box option index \(target) is out of range (0..<\(choices.count)).")
        }
        let targetVal = target < exportValues.count ? exportValues[target] : choices[target]
        annotation.widgetStringValue = targetVal
      } else if let customText = raw["value"] as? String {
        guard (flags & flagChoiceEdit) != 0 else {
          throw Failure(code: "form-argument", message: "Cannot set custom text on a non-editable combo box.")
        }
        annotation.widgetStringValue = customText
      }
    case "listBox":
      let choices = annotation.choices ?? []
      let exportValues = annotation.values ?? []
      let selectedIndices = (raw["selectedIndices"] as? [NSNumber])?.map { $0.intValue } ?? []
      let multiSelect = (flags & flagChoiceMultiSelect) != 0
      if selectedIndices.count > 1 && !multiSelect {
        throw Failure(code: "form-argument", message: "Multiple selection is not enabled on this list box.")
      }
      var selectedStrings: [String] = []
      for idx in selectedIndices {
        guard choices.indices.contains(idx) else {
          throw Failure(code: "form-index", message: "List box option index \(idx) is out of range (0..<\(choices.count)).")
        }
        selectedStrings.append(idx < exportValues.count ? exportValues[idx] : choices[idx])
      }
      if selectedStrings.isEmpty {
        annotation.widgetStringValue = nil
        annotation.removeValue(forAnnotationKey: .widgetValue)
      } else if selectedStrings.count == 1 {
        annotation.widgetStringValue = selectedStrings[0]
      } else {
        annotation.setValue(selectedStrings, forAnnotationKey: .widgetValue)
      }
    default:
      throw Failure(code: "form-unsupported", message: "Form field type \(actualType) is not editable.")
    }

    return read(annotation, index: index, page: page)
  }

  static func activateButton(annotationIndex: Int, page: PDFPage, document: PDFDocument) throws -> [String: Any] {
    let annotations = page.annotations
    guard annotations.indices.contains(annotationIndex) else {
      throw Failure(code: "form-index", message: "Annotation index \(annotationIndex) is out of range (0..<\(annotations.count)).")
    }
    let annotation = annotations[annotationIndex]
    guard isWidget(annotation) else {
      throw Failure(code: "form-argument", message: "Annotation at index \(annotationIndex) is not a form widget.")
    }

    var result: [String: Any] = ["didModifyForm": false]
    if let urlAction = annotation.action as? PDFActionURL, let url = urlAction.url {
      result["uri"] = url.absoluteString
      return result
    }
    if let goToAction = annotation.action as? PDFActionGoTo,
       let destPage = goToAction.destination.page {
      let pageIndex = document.index(for: destPage)
      if pageIndex != NSNotFound {
        result["destPageNumber"] = pageIndex + 1
        return result
      }
    }
    if let namedAction = annotation.action as? PDFActionNamed {
      switch namedAction.name {
      case .nextPage: result["namedAction"] = "NextPage"
      case .previousPage: result["namedAction"] = "PrevPage"
      case .firstPage: result["namedAction"] = "FirstPage"
      case .lastPage: result["namedAction"] = "LastPage"
      default: break
      }
      return result
    }
    if let resetAction = annotation.action as? PDFActionResetForm {
      let targetNames = Set(resetAction.fields ?? [])
      let exclude = resetAction.fieldsIncludedAreCleared == false
      var modified = false
      for pIdx in 0..<document.pageCount {
        guard let p = document.page(at: pIdx) else { continue }
        for a in p.annotations where isWidget(a) {
          let name = a.fieldName ?? ""
          let shouldReset: Bool
          if targetNames.isEmpty {
            shouldReset = true
          } else {
            shouldReset = exclude ? !targetNames.contains(name) : targetNames.contains(name)
          }
          if shouldReset {
            let rawDv = defaultFieldValue(a)
            switch a.widgetFieldType {
            case .text:
              a.widgetStringValue = (rawDv as? String) ?? ""
              modified = true
            case .button where a.widgetControlType != .pushButtonControl:
              let dvName = (rawDv as? String)?.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
              let onName = a.buttonWidgetStateString
              if let dvName = dvName, !dvName.isEmpty, dvName != "Off", dvName == onName {
                a.buttonWidgetState = .onState
              } else {
                a.buttonWidgetState = .offState
              }
              modified = true
            case .choice:
              if let dvArray = rawDv as? [String], !dvArray.isEmpty {
                a.setValue(dvArray, forAnnotationKey: .widgetValue)
              } else if let dvString = rawDv as? String, !dvString.isEmpty {
                a.widgetStringValue = dvString
              } else {
                a.widgetStringValue = nil
                a.removeValue(forAnnotationKey: .widgetValue)
              }
              modified = true
            default:
              break
            }
          }
        }
      }
      result["didModifyForm"] = modified
      return result
    }
    // Check raw /A dictionary for /Hide action
    if let rawAction = annotation.value(forAnnotationKey: .action) as? [AnyHashable: Any],
       let sName = (rawAction["S"] ?? rawAction["/S"]) as? String,
       sName.trimmingCharacters(in: CharacterSet(charactersIn: "/")) == "Hide" {
      let hideFlag = (rawAction["H"] ?? rawAction["/H"]) as? Bool ?? true
      let targetName = (rawAction["T"] ?? rawAction["/T"]) as? String
      if let targetName = targetName, !targetName.isEmpty {
        var modified = false
        for pIdx in 0..<document.pageCount {
          guard let p = document.page(at: pIdx) else { continue }
          for a in p.annotations where isWidget(a) && a.fieldName == targetName {
            var f = (a.value(forAnnotationKey: .flags) as? NSNumber)?.intValue ?? 0
            if hideFlag { f |= 2 } else { f &= ~2 }
            a.setValue(NSNumber(value: f), forAnnotationKey: .flags)
            a.shouldDisplay = !hideFlag
            modified = true
          }
        }
        result["didModifyForm"] = modified
      }
    }
    return result
  }

  private static func isWidget(_ annotation: PDFAnnotation) -> Bool {
    let typeName = (annotation.type ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    return typeName == "Widget"
  }

  private static func resolvedFlags(_ annotation: PDFAnnotation) -> Int {
    var flags = (annotation.value(forAnnotationKey: PDFAnnotationKey(rawValue: "/Ff")) as? NSNumber)?.intValue ?? 0
    if flags == 0, let parent = annotation.value(forAnnotationKey: PDFAnnotationKey(rawValue: "/Parent")) as? [AnyHashable: Any] {
      if let parentFf = (parent["Ff"] ?? parent["/Ff"]) as? NSNumber {
        flags = parentFf.intValue
      }
    }
    if annotation.isReadOnly { flags |= flagReadOnly }
    if annotation.isMultiline { flags |= flagTextMultiline }
    if annotation.isPasswordField { flags |= flagTextPassword }
    if annotation.hasComb { flags |= flagTextComb }
    switch annotation.widgetFieldType {
    case .button:
      switch annotation.widgetControlType {
      case .pushButtonControl: flags |= flagButtonPushbutton
      case .radioButtonControl:
        flags |= flagButtonRadio
        if !annotation.allowsToggleToOff { flags |= flagButtonNoToggleToOff }
      default: break
      }
    case .choice:
      if !annotation.isListChoice { flags |= flagChoiceCombo }
    default:
      break
    }
    return flags
  }

  private static func fieldType(_ annotation: PDFAnnotation, flags: Int) -> String {
    switch annotation.widgetFieldType {
    case .text:
      return "textField"
    case .button:
      switch annotation.widgetControlType {
      case .pushButtonControl: return "pushButton"
      case .radioButtonControl: return "radioButton"
      case .checkBoxControl: return "checkBox"
      default: return "unknown"
      }
    case .choice:
      return (flags & flagChoiceCombo) != 0 ? "comboBox" : "listBox"
    case .signature:
      return "signature"
    default:
      return "unknown"
    }
  }

  private static func controlMetrics(for annotation: PDFAnnotation, on page: PDFPage) -> (Int, Int) {
    let name = annotation.fieldName ?? ""
    guard !name.isEmpty else { return (0, 1) }
    var count = 0
    var idx = 0
    for other in page.annotations where isWidget(other) {
      if other.fieldName == name && other.widgetFieldType == annotation.widgetFieldType {
        if other === annotation { idx = count }
        count += 1
      }
    }
    return (idx, max(1, count))
  }

  private static func defaultFieldValue(_ annotation: PDFAnnotation) -> Any? {
    if let direct = annotation.value(forAnnotationKey: PDFAnnotationKey(rawValue: "/DV")) {
      return direct
    }
    if let parent = annotation.value(forAnnotationKey: PDFAnnotationKey(rawValue: "/Parent")) as? [AnyHashable: Any] {
      return parent["DV"] ?? parent["/DV"]
    }
    return nil
  }

  private static func selectedChoiceValues(for annotation: PDFAnnotation) -> Set<String> {
    if let arr = annotation.value(forAnnotationKey: .widgetValue) as? [String] {
      return Set(arr)
    }
    if let str = annotation.widgetStringValue, !str.isEmpty {
      return [str]
    }
    return []
  }

  private static func additionalActionScripts(_ annotation: PDFAnnotation) -> [String: String]? {
    guard let aa = annotation.value(forAnnotationKey: PDFAnnotationKey(rawValue: "/AA")) as? [AnyHashable: Any] else {
      return nil
    }
    let mapping: [(String, String)] = [
      ("K", "keystrokeScript"),
      ("F", "formatScript"),
      ("V", "validateScript"),
      ("C", "calculateScript")
    ]
    var out: [String: String] = [:]
    for (pdfKey, dartKey) in mapping {
      if let entry = (aa[pdfKey] ?? aa["/\(pdfKey)"]) as? [AnyHashable: Any],
         let js = (entry["JS"] ?? entry["/JS"]) as? String, !js.isEmpty {
        out[dartKey] = js
      }
    }
    return out.isEmpty ? nil : out
  }
}
