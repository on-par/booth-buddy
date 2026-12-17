// LANE M owns the body. Frozen surface: @Observable BrainAppModel with init(runtime:). STUB.
import Foundation
import Observation

@Observable
public final class BrainAppModel {
    public let runtime: BrainRuntime
    public init(runtime: BrainRuntime = .shared) { self.runtime = runtime }
}
