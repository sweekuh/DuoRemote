@_exported import Glibc

// Typed as Darwin has them.
public let SOCK_STREAM = Int32(Glibc.SOCK_STREAM.rawValue)
public let SOCK_DGRAM = Int32(Glibc.SOCK_DGRAM.rawValue)
public let IPPROTO_UDP = Int32(Glibc.IPPROTO_UDP)
