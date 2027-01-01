// Read-only activity producer candidate index for pinned 50.41.1.0.
// @category STRAP.Research
import ghidra.app.script.GhidraScript;
import ghidra.program.model.listing.Function;
import ghidra.program.model.listing.Instruction;
import ghidra.program.model.listing.InstructionIterator;
import ghidra.program.model.scalar.Scalar;
import ghidra.program.model.symbol.Reference;
import ghidra.program.model.symbol.ReferenceIterator;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.StandardOpenOption;
import java.util.Locale;
import java.util.Map;
import java.util.TreeMap;
import java.util.HashSet;
import java.util.Set;
import java.util.concurrent.TimeUnit;

public class StrapFirmwareActivityWriters extends GhidraScript {
    private static final String SHA =
        "74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80";
    private static final Path OUTPUT =
        Path.of("C:/STRAP-MCP/diagnostics/firmware-activity-writers.log");
    private static final int MAX_PER_KEY = 60;
    private static final int MAX_XREFS = 8;
    private static final int MAX_FUNCTIONS = 300;

    private boolean watched(long n) {
        return (n >= 0xa10 && n <= 0xa18) || (n >= 0x1a10 && n <= 0x1a18);
    }

    @Override
    public void run() throws Exception {
        if (currentProgram == null ||
            !SHA.equalsIgnoreCase(currentProgram.getExecutableSHA256()) ||
            currentProgram.getLanguage().isBigEndian()) {
            printerr("Wrong or unverified firmware; no report.");
            return;
        }
        if (!Files.isDirectory(OUTPUT.getParent()) || Files.exists(OUTPUT)) {
            printerr("Diagnostics folder missing or report already exists.");
            return;
        }
        long deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(180);
        StringBuilder out = new StringBuilder("STRAP_FIRMWARE_ACTIVITY_WRITER_INDEX_V1\n");
        out.append("sha256=").append(SHA)
           .append("\nimage_base=").append(currentProgram.getImageBase())
           .append("\nfunctions=").append(currentProgram.getFunctionManager().getFunctionCount())
           .append("\nprogram_addresses_not_live_runtime=true\n");
        Map<String,Integer> counts = new TreeMap<>();
        Set<String> expanded = new HashSet<>();
        InstructionIterator it = currentProgram.getListing().getInstructions(true);
        long inspected = 0;
        boolean capped = false;
        while (it.hasNext() && System.nanoTime() < deadline) {
            monitor.checkCancelled();
            Instruction ins = it.next();
            inspected++;
            String mnemonic = ins.getMnemonicString().toUpperCase(Locale.ROOT);
            String kind;
            if (mnemonic.startsWith("STR") || mnemonic.startsWith("VSTR") ||
                mnemonic.startsWith("STM")) kind = "store_candidate";
            else if (mnemonic.startsWith("LDR") || mnemonic.startsWith("VLDR") ||
                     mnemonic.startsWith("LDM")) kind = "read_candidate";
            else if (mnemonic.startsWith("ADD") || mnemonic.startsWith("SUB"))
                kind = "address_candidate";
            else continue;
            Set<Long> seen = new HashSet<>();
            for (int op = 0; op < ins.getNumOperands(); op++) {
                for (Object obj : ins.getOpObjects(op)) {
                    if (!(obj instanceof Scalar)) continue;
                    long n = ((Scalar)obj).getUnsignedValue();
                    if (!watched(n) || !seen.add(n)) continue;
                    String key = kind + ":0x" + Long.toHexString(n);
                    int count = counts.getOrDefault(key, 0);
                    counts.put(key, count + 1);
                    if (count >= MAX_PER_KEY) { capped = true; continue; }
                    Function fn = currentProgram.getFunctionManager()
                        .getFunctionContaining(ins.getAddress());
                    out.append(key).append(" at=").append(ins.getAddress())
                       .append(" mnemonic=").append(mnemonic);
                    if (fn != null) out.append(" function=").append(fn.getEntryPoint());
                    out.append('\n');
                    if (fn != null && expanded.size() < MAX_FUNCTIONS &&
                        expanded.add(fn.getEntryPoint().toString())) {
                        ReferenceIterator refs = currentProgram.getReferenceManager()
                            .getReferencesTo(fn.getEntryPoint());
                        int xrefs = 0;
                        while (refs.hasNext() && xrefs < MAX_XREFS &&
                               System.nanoTime() < deadline) {
                            monitor.checkCancelled();
                            Reference ref = refs.next();
                            xrefs++;
                            Function parent = currentProgram.getFunctionManager()
                                .getFunctionContaining(ref.getFromAddress());
                            out.append("  xref=").append(ref.getFromAddress())
                               .append(" type=").append(ref.getReferenceType());
                            if (parent != null)
                                out.append(" caller=").append(parent.getEntryPoint());
                            out.append('\n');
                        }
                        if (refs.hasNext()) out.append("  xrefs_capped_or_incomplete=true\n");
                    }
                }
            }
        }
        out.append("instruction_scan_complete=").append(!it.hasNext())
           .append("\ninstructions_inspected=").append(inspected)
           .append("\nrows_capped=").append(capped)
           .append("\ncaller_functions_expanded=").append(expanded.size()).append('\n');
        for (Map.Entry<String,Integer> e : counts.entrySet())
            out.append("count ").append(e.getKey()).append("=").append(e.getValue()).append('\n');
        out.append("NOTE: immediate operands are only candidates. Confirm register base, ")
           .append("reachable producer and data flow. Aliased, indirect, optimized or ")
           .append("unanalyzed stores may be missed. No sport or timing semantic is proven.\n");
        monitor.checkCancelled();
        Files.writeString(OUTPUT, out.toString(), StandardCharsets.UTF_8,
            StandardOpenOption.CREATE_NEW, StandardOpenOption.WRITE);
        println("Activity writer candidate report: " + OUTPUT);
    }
}
