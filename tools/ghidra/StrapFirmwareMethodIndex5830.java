// Local, owner-run, read-only Swift method index for the pinned WHOOP 5.83.0.
// @category STRAP.Research
import ghidra.app.script.GhidraScript;
import ghidra.program.model.address.Address;
import ghidra.program.model.listing.Function;
import ghidra.program.model.mem.MemoryBlock;
import ghidra.program.model.symbol.ReferenceIterator;
import ghidra.program.model.symbol.Reference;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.StandardOpenOption;
import java.util.HashSet;
import java.util.LinkedHashSet;
import java.util.Set;

public class StrapFirmwareMethodIndex5830 extends GhidraScript {
    private static final String SHA =
        "c2c49c27a2cf53bebeeed9a19b18ef87f7ed5e48500f1c8adf6672bcc691d31e";
    private static final Path OUTPUT =
        Path.of("C:/STRAP-MCP/diagnostics/firmware-method-index-5830.log");

    // Seeds are from the owner-generated firmware-ghidra-index-5830.log.
    // They are metadata references, not presumed executable addresses.
    private static final String[] TYPES = {
        "FirmwareUpdatesAPIService", "FirmwareUpdatesRepository",
        "FirmwareArchive", "GenericFirmwareUpdateProcess",
        "HarvardFirmwareUpdateProcess", "FirmwareUpdatesInteractor",
        "FirmwareUpdateStatusPublisher"
    };
    private static final long[][] SEEDS = {
        {0x10bf38550L, 0x10bf38570L, 0x10bf38530L},
        {0x10bf39de8L, 0x10bf39e08L, 0x10bf39dc8L},
        {0x10bf387b0L, 0x10bf387d0L, 0x10bf38790L},
        {0x10bf38878L, 0x10bf38898L, 0x10bf38858L},
        {0x10bf391c8L, 0x10bf391e8L, 0x10bf391a8L},
        {0x10bf37d98L, 0x10bf38028L, 0x10bf381c8L},
        {0x10bf37ac0L, 0x10bf37af8L, 0x10bf37aa0L}
    };
    private static final int MAX_METHODS = 128;
    private static final int MAX_XREFS = 12;
    private static final int MAX_DIRECT_CALLS = 12;
    private static final int MAX_CALL_DEPTH = 2;
    private static final int MAX_EXPANDED = 450;
    private final StringBuilder out = new StringBuilder();
    private final Set<Address> expanded = new HashSet<>();

    @Override
    public void run() throws Exception {
        if (currentProgram == null ||
            !SHA.equalsIgnoreCase(currentProgram.getExecutableSHA256()) ||
            currentProgram.getLanguage().isBigEndian()) {
            printerr("Wrong or unverified program; no output.");
            return;
        }
        if (!Files.isDirectory(OUTPUT.getParent()) || Files.exists(OUTPUT)) {
            printerr("Output folder missing or report already exists; no write.");
            return;
        }
        out.append("STRAP_FIRMWARE_METHOD_INDEX_V1\nprogram_sha256=").append(SHA)
           .append("\nfunctions=").append(currentProgram.getFunctionManager().getFunctionCount())
           .append("\nRead-only; addresses and fixed labels only. No raw strings or code.\n");
        for (int i = 0; i < TYPES.length; i++) {
            monitor.checkCancelled();
            String name = TYPES[i];
            out.append("\nTYPE ").append(name).append('\n');
            Set<Address> found = new LinkedHashSet<>();
            // Search only a small aligned window around the observed metadata references.
            // Validate the exact expected type name via the Swift ABI name relative pointer.
            for (long seed : SEEDS[i]) {
                for (int delta = -96; delta <= 96; delta += 4) {
                    monitor.checkCancelled();
                    Address at = toAddr(seed + delta);
                    if (matchesDescriptor(at, name)) found.add(at);
                }
            }
            if (found.isEmpty()) out.append("descriptor_not_resolved\n");
            for (Address desc : found) {
                monitor.checkCancelled();
                try {
                    inspectDescriptor(desc);
                } catch (Exception ex) {
                    monitor.checkCancelled();
                    out.append("descriptor_parse_incomplete=").append(desc).append('\n');
                }
            }
        }
        out.append("\nNOTE: no method found is not proof of absence; final, generic, ")
           .append("async, inlined, indirect and stripped methods may remain unresolved.\n");
        out.append("expanded_functions=").append(expanded.size()).append('\n');
        monitor.checkCancelled();
        Files.writeString(OUTPUT, out.toString(), StandardCharsets.UTF_8,
                          StandardOpenOption.CREATE_NEW, StandardOpenOption.WRITE);
        println("Firmware method index written: " + OUTPUT);
    }

    private boolean readable(Address a, int bytes) {
        if (a == null || bytes <= 0) return false;
        try {
            MemoryBlock block = currentProgram.getMemory().getBlock(a);
            return block != null && block.isInitialized() &&
                   block.contains(a.add(bytes - 1));
        } catch (Exception e) { return false; }
    }

    private int word(Address a) throws Exception {
        if (!readable(a, 4)) throw new IllegalArgumentException("unmapped word");
        return currentProgram.getMemory().getInt(a);
    }

    private Address relative(Address slot) throws Exception {
        int delta = word(slot);
        return delta == 0 ? null : slot.add((long) delta);
    }

    private boolean matchesDescriptor(Address a, String name) {
        try {
            MemoryBlock block = currentProgram.getMemory().getBlock(a);
            if (block == null || block.isExecute() || !readable(a, 44)) return false;
            int flags = word(a);
            if ((flags & 0x1f) != 16) return false; // Swift ContextDescriptorKind::Class
            Address str = relative(a.add(8));
            byte[] expected = name.getBytes(StandardCharsets.US_ASCII);
            if (!readable(str, expected.length + 1)) return false;
            for (int j = 0; j < expected.length; j++)
                if (currentProgram.getMemory().getByte(str.add(j)) != expected[j]) return false;
            return currentProgram.getMemory().getByte(str.add(expected.length)) == 0;
        } catch (Exception e) { return false; }
    }

    private void inspectDescriptor(Address desc) throws Exception {
        int flags = word(desc);
        int specific = flags >>> 16;
        boolean generic = (flags & 0x80) != 0;
        boolean resilient = (specific & 0x2000) != 0;
        boolean vtable = (specific & 0x8000) != 0;
        boolean overrides = (specific & 0x4000) != 0;
        out.append("descriptor=").append(desc)
           .append(" generic=").append(generic)
           .append(" resilient=").append(resilient)
           .append(" vtable=").append(vtable)
           .append(" overrides=").append(overrides).append('\n');
        reportFunction("metadata_accessor", relative(desc.add(12)));
        reportCodeXrefs(desc, "descriptor");
        // Public Swift ABI: non-generic fixed class descriptor is 44 bytes,
        // followed by optional resilient-superclass and initialization records,
        // then vtable and override table. Generic trailing objects are not guessed.
        // https://github.com/swiftlang/swift/blob/main/include/swift/ABI/Metadata.h
        // https://github.com/swiftlang/swift/blob/main/include/swift/ABI/MetadataValues.h
        if (generic || (specific & 3) == 3) {
            out.append("unsupported_descriptor_layout\n");
            return;
        }
        Address cursor = desc.add(44);
        if (resilient) cursor = cursor.add(4);
        int init = specific & 3;
        if (init == 1) cursor = cursor.add(12);
        else if (init == 2) cursor = cursor.add(4);

        if (vtable) {
            int count = word(cursor.add(4));
            long offset = Integer.toUnsignedLong(word(cursor));
            if (count < 0 || count > MAX_METHODS || offset > 4096 ||
                !readable(cursor, 8 + 8 * count)) {
                out.append("vtable_bounds_rejected\n");
                return;
            }
            out.append("vtable_count=").append(count).append('\n');
            cursor = cursor.add(8);
            for (int i = 0; i < count; i++) {
                monitor.checkCancelled();
                int methodFlags = word(cursor);
                Address target = relative(cursor.add(4));
                if ((methodFlags & 0xf) > 5 || (methodFlags & 0x40) != 0) {
                    out.append("method ").append(i).append(" unsupported_or_async\n");
                } else {
                    reportFunction("method_" + i, target);
                }
                cursor = cursor.add(8);
            }
        }
        if (overrides) {
            int count = word(cursor);
            if (count < 0 || count > MAX_METHODS || !readable(cursor, 4 + 12 * count)) {
                out.append("override_bounds_rejected\n");
                return;
            }
            out.append("override_count=").append(count).append('\n');
            cursor = cursor.add(4);
            for (int i = 0; i < count; i++) {
                monitor.checkCancelled();
                reportFunction("override_" + i, relative(cursor.add(8)));
                cursor = cursor.add(12);
            }
        }
    }

    private Function verifiedFunction(Address at) {
        if (at == null) return null;
        MemoryBlock block = currentProgram.getMemory().getBlock(at);
        if (block == null || !block.isExecute()) return null;
        return currentProgram.getFunctionManager().getFunctionAt(at);
    }

    private void reportFunction(String label, Address at) throws Exception {
        Function fn = verifiedFunction(at);
        if (fn == null) {
            out.append(label).append(" unresolved\n");
            return;
        }
        out.append(label).append(" function=").append(fn.getEntryPoint()).append('\n');
        reportCodeXrefs(fn.getEntryPoint(), label);
        expand(fn, 0);
    }

    private void reportCodeXrefs(Address at, String label) throws Exception {
        ReferenceIterator it = currentProgram.getReferenceManager().getReferencesTo(at);
        int scanned = 0;
        while (it.hasNext() && scanned++ < MAX_XREFS) {
            monitor.checkCancelled();
            Reference ref = it.next();
            Function fn = currentProgram.getFunctionManager().getFunctionContaining(ref.getFromAddress());
            if (fn != null) {
                out.append("  caller ").append(label).append(" function=")
                   .append(fn.getEntryPoint()).append(" site=").append(ref.getFromAddress())
                   .append('\n');
            }
        }
        if (it.hasNext()) out.append("  xrefs_capped\n");
    }

    private void expand(Function fn, int depth) throws Exception {
        if (depth >= MAX_CALL_DEPTH || expanded.size() >= MAX_EXPANDED ||
            !expanded.add(fn.getEntryPoint())) return;
        if (fn.getBody().getNumAddresses() > 100000) {
            out.append("  call_scan_skipped_large function=").append(fn.getEntryPoint()).append('\n');
            return;
        }
        int n = 0;
        // Function manager uses existing analyzed references; no execution.
        // Only local executable function addresses are exported, no names or literals.
        for (Function target : fn.getCalledFunctions(monitor)) {
            monitor.checkCancelled();
            if (verifiedFunction(target.getEntryPoint()) == null) continue;
            if (n++ >= MAX_DIRECT_CALLS) {
                out.append("  calls_capped function=").append(fn.getEntryPoint()).append('\n');
                break;
            }
            out.append("  call from=").append(fn.getEntryPoint())
               .append(" to=").append(target.getEntryPoint()).append('\n');
            expand(target, depth + 1);
        }
    }
}
