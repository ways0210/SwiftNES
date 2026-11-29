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
                
                return cartridge.read(from: address)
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
