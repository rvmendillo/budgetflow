import Foundation
import BudgetFlowCore

// bfengine: reads one JSON request from stdin, writes one JSON reply to stdout. Used by the companion server.
let input = FileHandle.standardInput.readDataToEndOfFile()
FileHandle.standardOutput.write(EngineAPI.run(json: input))
