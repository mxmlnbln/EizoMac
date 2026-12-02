import os

/// Unified-log logger with public (not redacted) messages, so brightness changes can be traced afterwards:
/// `log show --last 12h --info --predicate 'subsystem == "io.github.mxmlnbln.EizoMac"'`
let log = Logger(subsystem: "io.github.mxmlnbln.EizoMac", category: "app")
