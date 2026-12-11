// Stub: the IOKit power management (IOKit.pwr_mgt) the macOS runner's
// AppDelegate uses, as Swift imports it, but for Core Foundation's strings:
// check.sh imports the submodule as IOKit and drops `as CFString`, so the
// names are plain Strings here.
public typealias IOReturn = Int32
public let kIOReturnSuccess: IOReturn = 0

public typealias IOPMAssertionID = UInt32
public typealias IOPMAssertionLevel = UInt32
public let kIOPMAssertionLevelOn = 255
public let kIOPMAssertPreventUserIdleDisplaySleep = "PreventUserIdleDisplaySleep"

@discardableResult
public func IOPMAssertionCreateWithName(
  _ type: String!, _ level: IOPMAssertionLevel, _ name: String!, _ id: UnsafeMutablePointer<IOPMAssertionID>!
) -> IOReturn { kIOReturnSuccess }

@discardableResult
public func IOPMAssertionRelease(_ id: IOPMAssertionID) -> IOReturn { kIOReturnSuccess }
