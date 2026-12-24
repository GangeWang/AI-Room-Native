// Public Core interface for Git, command transport and process execution.
import AIROOMGit
import AIROOMCommandWire
import AIROOMTransport
import AIROOMProcesses

public typealias GitRunning = AIROOMGit.GitRunning
public typealias GitResult = AIROOMGit.GitResult
public typealias GitRunError = AIROOMGit.GitRunError
public typealias GitProcessRunner = AIROOMGit.GitProcessRunner

public typealias MCPWire = AIROOMTransport.MCPWire
public typealias CommandLinkClient = AIROOMCommandWire.CommandLinkClient
public typealias CommandTools = AIROOMCommandWire.CommandTools
public typealias CommandToolCall = AIROOMCommandWire.CommandToolCall
public typealias CommandCaller = AIROOMCommandWire.CommandCaller
public typealias CommandLinkMessage = AIROOMCommandWire.CommandLinkMessage
public typealias CommandMCPBridge = AIROOMCommandWire.CommandMCPBridge
public typealias CommandToolReply = AIROOMCommandWire.CommandToolReply

public typealias LineSocket = AIROOMTransport.LineSocket
public typealias LineSocketListening = AIROOMTransport.LineSocketListening
public typealias LineSocketError = AIROOMTransport.LineSocketError
public typealias OBSLog = AIROOMTransport.OBSLog

public typealias ArchitectureGuard = AIROOMProcesses.ArchitectureGuard
public typealias ArchitectureError = AIROOMProcesses.ArchitectureError
package typealias CommandLinkConnection = AIROOMCommandWire.CommandLinkConnection
#if canImport(Darwin) || canImport(Glibc)
public typealias LineSocketListener = AIROOMTransport.LineSocketListener
#endif
#if canImport(Darwin)
public typealias WebSocketVTSTransport = AIROOMTransport.WebSocketVTSTransport
#endif

typealias AgentSessionInput = AIROOMProcesses.AgentSessionInput
typealias ChildProcess = AIROOMProcesses.ChildProcess
typealias ProcessOutput = AIROOMProcesses.ProcessOutput
typealias StdinWriter = AIROOMProcesses.StdinWriter
typealias ExecutableDiscovery = AIROOMProcesses.ExecutableDiscovery
typealias MacExecutableLayout = AIROOMProcesses.MacExecutableLayout
