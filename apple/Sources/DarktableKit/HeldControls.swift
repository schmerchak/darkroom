import Observation

/// the inspector's controls while they are held or typed in. what a control
/// changes from the press to the release is one step of undo, and is meant
/// for the photo it was pressed on. a control tells neither by itself: it can
/// go away while it is held, and never hear the release, and the photo can
/// change under it, as the inspector's controls stay for the next one
@MainActor
public final class HeldControls {
  /// one press of a control, until its release
  @MainActor
  public final class Hold {
    /// not released, and still of the photo in the window
    public private(set) var isOpen = true
    private let ended: (_ canceled: Bool) -> Void

    fileprivate init(_ ended: @escaping (Bool) -> Void) { self.ended = ended }

    /// released, or gone: its step closes. once
    public func end() { close(canceled: false) }
    /// what it changed is taken back, with no step
    public func cancel() { close(canceled: true) }

    fileprivate func close(canceled: Bool) {
      guard isOpen else { return }
      isOpen = false
      ended(canceled)
    }

    /// the photo is gone, and its undo with it: there is no step to close
    fileprivate func drop() { isOpen = false }

    /// a control that went away with its hold
    isolated deinit { close(canceled: false) }
  }

  private let began: () -> Void
  private let ended: (_ canceled: Bool) -> Void
  private weak var held: Hold?
  private weak var typed: TypedNumber?

  /// `began`: a step of undo opens; `ended`: it closes, or is taken back
  public init(began: @escaping () -> Void, ended: @escaping (_ canceled: Bool) -> Void) {
    (self.began, self.ended) = (began, ended)
  }

  /// a control is pressed. one still held is not any more
  public func hold() -> Hold {
    held?.end()
    began()
    let hold = Hold(ended)
    held = hold
    return hold
  }

  fileprivate func typing(_ number: TypedNumber) { typed = number }

  /// a number being typed is set now, for the photo still in the window.
  /// whether there was one
  @discardableResult public func finishTyping() -> Bool {
    guard let typed, typed.text != nil else { return false }
    typed.commit()
    return true
  }

  /// another photo: what is held or typed was for the last one
  public func photoChanged() {
    held?.drop()
    typed?.drop()
  }
}

/// a slider's part of it: whether what it says counts, and its span, which
/// stays as it was pressed. worked out from the value, it would shrink under
/// the pointer when a value past the everyday stretch is dragged back
@MainActor @Observable
public final class SliderHold {
  /// while it is held
  public private(set) var span: ClosedRange<Double>?
  @ObservationIgnored private var hold: HeldControls.Hold?

  public init() {}

  public var isHeld: Bool { hold != nil }
  /// not once the photo changed under it, until it is released. moved
  /// without a press, as by VoiceOver, it does
  public var takes: Bool { hold?.isOpen ?? true }

  public func pressed(in controls: HeldControls?, span: ClosedRange<Double>? = nil) {
    hold = controls?.hold()
    self.span = span
  }

  public func released() {
    hold?.end()
    hold = nil
    if span != nil { span = nil }
  }
}

/// a number while it is typed into its field
@MainActor @Observable
public final class TypedNumber {
  /// nil: the field shows the setting's value
  public private(set) var text: String?
  /// the field as it was drawn last
  @ObservationIgnored private var field: (value: Double, format: ValueFormat, commit: (Double) -> Bool)?

  public init() {}

  /// what the field shows. `commit` answers false for a number the setting
  /// does not take
  public func shown(over value: Double, format: ValueFormat, commit: @escaping (Double) -> Bool) -> String {
    field = (value, format, commit)
    return text ?? format.format(value)
  }

  public func type(_ text: String, in controls: HeldControls?) {
    self.text = text
    controls?.typing(self)
  }

  /// sets what was typed, if it was changed. the field then shows the
  /// setting's value, which may be another: held to its limits, or not taken.
  /// false for one that is not taken, or no number
  @discardableResult public func commit() -> Bool {
    guard let typed = text, let field else { return true }
    text = nil
    do {
      guard let number = try field.format.edited(typed, from: field.value) else { return true }
      return field.commit(number)
    } catch {
      return false
    }
  }

  public func drop() { if text != nil { text = nil } }
}
