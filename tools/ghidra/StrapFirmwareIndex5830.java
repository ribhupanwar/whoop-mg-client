// Read-only metadata index for the owner's already analyzed WHOOP 5.83.0 binary.
// @category STRAP.Research
// @author STRAP
import ghidra.app.script.GhidraScript;
import ghidra.program.model.address.Address;
import ghidra.program.model.listing.Data;
import ghidra.program.model.listing.DataIterator;
import ghidra.program.model.listing.Function;
import ghidra.program.model.symbol.Reference;
import ghidra.program.model.symbol.ReferenceIterator;
import ghidra.program.model.symbol.Symbol;
import ghidra.program.model.symbol.SymbolIterator;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.StandardOpenOption;
import java.util.HashSet;
import java.util.Locale;
import java.util.Set;
import java.util.concurrent.TimeUnit;

public class StrapFirmwareIndex5830 extends GhidraScript {
    private static final String SHA =
        "c2c49c27a2cf53bebeeed9a19b18ef87f7ed5e48500f1c8adf6672bcc691d31e";
    private static final Path OUTPUT =
        Path.of("C:/STRAP-MCP/diagnostics/firmware-ghidra-index-5830.log");
    // Names are search leads from older repository research, not 5.83.0 assertions.
    // Only these fixed labels and addresses are written, never matched string contents,
    // URLs, keys, account identifiers, decompilations, memory bytes or firmware images.
    private static final String[] TERMS = {
        "FirmwareUpdatesAPIService", "FirmwareUpdatesRepository",
        "getFirmwareUpdateImage", "checkForFirmwareUpdate",
        "reportFirmwareUpdateResult", "FirmwareUpdatesInteractor",
        "FirmwareUpdateStatusPublisher", "GenericFirmwareUpdateProcess",
        "FirmwareArchive", "WhoopZipArchive", "firmware_updates_cache",
        "transferFirmwareImage", "startFirmwareImageTransfer",
        "verifyFirmwareImage", "processFirmwareImage",
        "waitForDeviceToDisconnect", "waitForDeviceToReconnect",
        "Publisher+cleanup", "gCurrentFirmwareFilename",
        "gFirmwareUpdateStrapBatteryMin", "HarvardFirmwareUpdateProcess",
        "performNordicFirmwareUpdate", "FirmwareUpdateNotificationsStrings",
        "WhoopFirmwareUpdateStrings"
    };
    private static final int MATCH_LIMIT = 10;
    private static final int XREF_LIMIT = 8;
    private static final int INDIRECT_LIMIT = 3;
    private final StringBuilder report = new StringBuilder();
    private final int[][] counts = new int[2][TERMS.length];
    private final boolean[][] capped = new boolean[2][TERMS.length];
    private final Set<String> emitted = new HashSet<>();
    private long deadline;

    @Override
    public void run() throws Exception {
        if (currentProgram == null ||
            !SHA.equalsIgnoreCase(currentProgram.getExecutableSHA256())) {
            printerr("Wrong or unverified input program; expected WHOOP 5.83.0 main binary.");
            return;
        }
        // A local user runs this script explicitly. Never overwrite an existing report.
        if (!Files.isDirectory(OUTPUT.getParent()) || Files.exists(OUTPUT)) {
            printerr("Shared diagnostics folder missing or report already exists. No write performed.");
            return;
        }
        deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(150);
        report.append("STRAP_FIRMWARE_INDEX_V1\nprogram_sha256=").append(SHA)
              .append("\nfunctions=").append(currentProgram.getFunctionManager().getFunctionCount())
              .append("\nmatch_limit_per_term_per_kind=").append(MATCH_LIMIT).append('\n');

        // Give the more targeted symbol and string passes separate time budgets.
        long symbolDeadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(45);
        SymbolIterator symbols = currentProgram.getSymbolTable().getAllSymbols(false);
        while (symbols.hasNext() && System.nanoTime() < symbolDeadline && withinBudget()) {
            monitor.checkCancelled();
            Symbol symbol = symbols.next();
            if (symbol.getAddress().isMemoryAddress()) {
                recordMatches(0, symbol.getName(), symbol.getAddress());
            }
        }
        boolean symbolsComplete = !symbols.hasNext();
        DataIterator data = currentProgram.getListing().getDefinedData(true);
        while (data.hasNext() && withinBudget()) {
            monitor.checkCancelled();
            Data item = data.next();
            if (!item.hasStringValue() || item.getLength() > 4096) continue;
            Object value = item.getValue();
            if (value instanceof String) {
                recordMatches(1, (String) value, item.getAddress());
            }
        }
        boolean stringsComplete = !data.hasNext();
        report.append("symbols_complete=").append(symbolsComplete)
              .append("\nstrings_complete=").append(stringsComplete).append('\n');
        for (int i = 0; i < TERMS.length; i++) {
            report.append("summary ").append(TERMS[i])
                  .append(" symbol_hits=").append(counts[0][i])
                  .append(" string_hits=").append(counts[1][i])
                  .append(" capped=").append(capped[0][i] || capped[1][i])
                  .append('\n');
        }
        report.append("NOTE: zero matches in an incomplete/capped scan do not prove absence.\n");
        monitor.checkCancelled();
        Files.writeString(OUTPUT, report.toString(), StandardCharsets.UTF_8,
                          StandardOpenOption.CREATE_NEW, StandardOpenOption.WRITE);
        println("Firmware address index written: " + OUTPUT);
        println("No analyzed program, firmware or device data was changed.");
    }

    private boolean withinBudget() {
        return System.nanoTime() < deadline;
    }

    private void recordMatches(int kind, String name, Address address) throws Exception {
        if (name == null || name.length() > 4096) return;
        String lower = name.toLowerCase(Locale.ROOT);
        for (int i = 0; i < TERMS.length && withinBudget(); i++) {
            if (!lower.contains(TERMS[i].toLowerCase(Locale.ROOT))) continue;
            if (counts[kind][i] >= MATCH_LIMIT) {
                capped[kind][i] = true;
                continue;
            }
            if (!emitted.add(kind + ":" + i + ":" + address)) continue;
            counts[kind][i]++;
            report.append(kind == 0 ? "symbol " : "string ").append(TERMS[i])
                  .append(" at=").append(address);
            Function own = currentProgram.getFunctionManager().getFunctionContaining(address);
            if (own != null) report.append(" function=").append(own.getEntryPoint());
            report.append('\n');
            ReferenceIterator refs = currentProgram.getReferenceManager().getReferencesTo(address);
            int n = 0;
            while (refs.hasNext() && n < XREF_LIMIT && withinBudget()) {
                monitor.checkCancelled();
                Reference ref = refs.next();
                n++;
                Address from = ref.getFromAddress();
                Function fn = currentProgram.getFunctionManager().getFunctionContaining(from);
                report.append("  xref=").append(from)
                      .append(" type=").append(ref.getReferenceType());
                if (fn != null) report.append(" function=").append(fn.getEntryPoint());
                report.append('\n');
                if (fn == null && from.isMemoryAddress() && !from.equals(address)) {
                    // One additional data-reference hop. No recursion, no raw bytes.
                    ReferenceIterator indirect =
                        currentProgram.getReferenceManager().getReferencesTo(from);
                    int j = 0;
                    while (indirect.hasNext() && j < INDIRECT_LIMIT && withinBudget()) {
                        monitor.checkCancelled();
                        Address caller = indirect.next().getFromAddress();
                        j++;
                        Function enclosing =
                            currentProgram.getFunctionManager().getFunctionContaining(caller);
                        report.append("    indirect=").append(caller);
                        if (enclosing != null) {
                            report.append(" function=").append(enclosing.getEntryPoint());
                        }
                        report.append('\n');
                    }
                    if (indirect.hasNext()) report.append("    indirect_capped=true\n");
                }
            }
            if (refs.hasNext()) report.append("  xrefs_capped_or_incomplete=true\n");
        }
    }
}
