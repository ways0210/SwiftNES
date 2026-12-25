/// A decoded NES Game Genie code. Addresses are CPU PRG-ROM addresses ($8000-$FFFF).
public struct GameGenieCode: Sendable, Equatable {
    public let address: UInt16
    public let replacement: UInt8
    public let compare: UInt8?

    public init(address: UInt16, replacement: UInt8, compare: UInt8? = nil) {
        precondition(address >= 0x8000, "Game Genie addresses must be in PRG-ROM space")
        self.address = address
        self.replacement = replacement
        self.compare = compare
    }

    /// Decodes a standard 6- or 8-character NES Game Genie code.
    public static func decode(_ code: String) -> GameGenieCode? {
        let normalized = code.uppercased().filter { !$0.isWhitespace && $0 != "-" }
        guard normalized.count == 6 || normalized.count == 8 else { return nil }

        let alphabet = Array("APZLGITYEOXUKSVN")
        var nibbles: [UInt16] = []
        for character in normalized {
            guard let index = alphabet.firstIndex(of: character) else { return nil }
            nibbles.append(UInt16(index))
        }

        let n = nibbles.map { Int($0) }

        let addressBits =
            ((n[3] & 0x07) << 12)
            | ((n[5] & 0x07) << 8)
            | ((n[4] & 0x08) << 8)
            | ((n[2] & 0x07) << 4)
            | ((n[1] & 0x08) << 4)
            | (n[4] & 0x07)
            | (n[3] & 0x08)
        let address = UInt16(0x8000 | addressBits)

        let lastIndex = n.count - 1
        let replacementBits =
            ((n[1] & 0x07) << 4)
            | ((n[0] & 0x08) << 4)
            | (n[0] & 0x07)
            | (n[lastIndex] & 0x08)
        let replacement = UInt8(replacementBits)

        var compare: UInt8? = nil
        if n.count == 8 {
            let compareBits =
                ((n[7] & 0x07) << 4)
                | ((n[6] & 0x08) << 4)
                | (n[6] & 0x07)
                | (n[5] & 0x08)
            compare = UInt8(compareBits)
        }

        return GameGenieCode(address: address, replacement: replacement, compare: compare)
    }
}

extension NES.CPU {
    public typealias MMU = MemoryManagementUnit
    
    /// Represents the CPU's address space within the NES.
    /// Handles memory mapping and access to various components including:
    /// - Internal RAM (0x0000-0x1FFF, mirrored every 0x800 bytes)
    /// - PPU registers (0x2000-0x3FFF, mirrored every 8 bytes)
    /// - APU and I/O registers (0x4000-0x4017)
    /// - Cartridge space (0x4020-0xFFFF)
    public class MemoryManagementUnit: Memory {
        var internalRAM: NES.RandomAccessMemory
        var cartridge: NES.Cartridge?
        private var gameGenieCodes: [GameGenieCode] = []
        var readPPURegister: ((_ register: UInt8) -> UInt8)?
        var writePPURegister: ((_ value: UInt8, _ register: UInt8) -> Void)?
        var handleOAMDMA: ((UInt8) -> Void)?
        var readController: ((_ player: NES.Controller.Player) -> UInt8)?
        var writeController: ((_ value: UInt8) -> Void)?
        var readAPUStatus: ((_ openBus: UInt8) -> UInt8)?
        var writeAPURegister: ((_ value: UInt8, _ address: UInt16) -> Void)?
        
        public init(
            internalRAM: NES.RandomAccessMemory = .init(),
            cartridge: NES.Cartridge? = nil,
            readPPURegister: ((_ register: UInt8) -> UInt8)? = nil,
            writePPURegister: ((_ value: UInt8, _ register: UInt8) -> Void)? = nil,
            handleOAMDMA: ((UInt8) -> Void)? = nil,
            readController: ((_ player: NES.Controller.Player) -> UInt8)? = nil,
            writeController: ((_ value: UInt8) -> Void)? = nil,
            readAPUStatus: ((_ openBus: UInt8) -> UInt8)? = nil,
            writeAPURegister: ((_ value: UInt8, _ address: UInt16) -> Void)? = nil
        ) {
            self.internalRAM = internalRAM
            self.cartridge = cartridge
            self.readPPURegister = readPPURegister
            self.writePPURegister = writePPURegister
            self.handleOAMDMA = handleOAMDMA
            self.readController = readController
            self.writeController = writeController
            self.readAPUStatus = readAPUStatus
            self.writeAPURegister = writeAPURegister
        }
        
        /// Accesses memory at the specified address and allows modification of the value.
        /// - Parameters:
        ///   - address: The memory address to access
        ///   - modify: A closure that receives a mutable reference to the value at the address
        /// - Note: This method handles memory mirroring and component-specific access rules
        func access(at address: UInt16, modify: (inout UInt8) -> Void) {
            var value = read(from: address)
            modify(&value)
            write(value, to: address)
        }
        
        /// Replaces the active Game Genie codes without modifying cartridge ROM data.
        public func setGameGenieCodes(_ codes: [GameGenieCode]) {
            gameGenieCodes = codes
        }

        public func read(from address: UInt16) -> UInt8 {
            switch address {
            case 0x0000...0x1FFF:
                // Internal RAM and its mirrors
                return internalRAM.read(from: MemoryMap.resolveRamAddress(address: address))
            case 0x2000...0x3FFF:
                guard let readPPURegister else {
                    NESLogger.error("Received access/modify request to PPU register, but no PPU register access handlers were provided")
                    return 0
                }
                
                let resolvedAddress = MemoryMap.resolvePpuRegister(address: address)
                
                return readPPURegister(resolvedAddress)
            case 0x4000...0x4014:
                // Write-only APU and OAM DMA registers return open bus ($40 from high byte of address).
                return 0x40
            case 0x4015:
                return readAPUStatus?(0x40) ?? 0
            case 0x4016, 0x4017:
                guard let readController else {
                    NESLogger.error("Received read request to controller port, but no controller handlers were provided")
                    return 0
                }
                
                return readController(address == 0x4016 ? .one : .two)
            case 0x4018...0x401F:
                // APU and IO functionality that is normally disabled
                return 0
            case 0x4020...0xFFFF:
                // Handled by Cartridges mapper
                guard let cartridge else {
                    NESLogger.error("Read request failed: Cartridge is nil for address: \(address) (\(String(address, radix: 16)))")
                    return 0
                }
                
                let originalValue = cartridge.read(from: address)
                guard address >= 0x8000 else { return originalValue }

                for code in gameGenieCodes where code.address == address {
                    if let compare = code.compare, compare != originalValue {
                        continue
                    }
                    return code.replacement
                }
                return originalValue
            default:
                // Switch's cases are exhaustive, but swift doesn't check for types that aren't enum, tuple, or the specific Bool struct (https://forums.swift.org/t/switch-on-int-with-exhaustive-cases-still-needs-default/49548)
                                                                                          //        _______
                                                                                          //       /       \
                fatalError("Switch wasn't exhaustive for \(address) (\(String(address, radix: 16))) 👁️👄👁️")
            }                                                                             //      |\       /|
        }                                                                                 //        ‾T‾‾‾T‾
                                                                                          //         ⅃   L
                                                                                          //  I am an ascii art god
        public func write(_ value: UInt8, to address: UInt16) {
            switch address {
            case 0x0000...0x1FFF:
                // Internal RAM and its mirrors
                internalRAM.write(value, to: MemoryMap.resolveRamAddress(address: address))
            case 0x2000...0x3FFF:
                guard let writePPURegister else {
                    NESLogger.error("Received access/modify request to PPU register, but no PPU register access handlers were provided")
                    return
                }
                
                let resolvedAddress = MemoryMap.resolvePpuRegister(address: address)
                
                writePPURegister(value, resolvedAddress)
            case 0x4014:
                handleOAMDMA?(value)
            case 0x4016:
                // Controller strobe. $4017 writes are the APU frame counter, not player two.
                guard let writeController else {
                    NESLogger.error("Received write request to controller port, but no controller handlers were provided")
                    return
                }
                
                writeController(value)
            case 0x4000...0x4013, 0x4015, 0x4017:
                writeAPURegister?(value, address)
            case 0x4018...0x401F:
                // APU and IO functionality that is normally disabled
                break
            case 0x4020...0xFFFF:
                // Handled by Cartridges mapper
                guard let cartridge else {
                    NESLogger.error("Read request failed: Cartridge is nil for address: \(address) (\(String(address, radix: 16)))")
                    return
                }
                
                cartridge.write(value, to: address)
            default:
                fatalError("Switch wasn't exhaustive for \(address) (\(String(address, radix: 16))) 👁️👄👁️")
            }
        }
    }
}
