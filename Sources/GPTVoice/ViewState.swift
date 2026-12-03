import SwiftUI

// Use the public property wrapper explicitly. The macOS 27 CLT SDK also exports a
// same-named @ViewState macro whose optional plugin only ships in full Xcode.
typealias ViewState<Value> = SwiftUI.State<Value>
