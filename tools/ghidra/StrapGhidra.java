// STRAP-PC bounded, read-only program metadata and analysis queries.
// @category STRAP
import ghidra.app.decompiler.DecompInterface;
import ghidra.app.decompiler.DecompileResults;
import ghidra.app.script.GhidraScript;
import ghidra.program.model.address.Address;
import ghidra.program.model.address.AddressSet;
import ghidra.program.model.listing.Function;
import ghidra.program.model.listing.FunctionIterator;
import ghidra.program.model.listing.Instruction;
import ghidra.program.model.listing.InstructionIterator;
import ghidra.program.model.listing.Program;
import ghidra.program.model.mem.MemoryBlock;
import ghidra.program.model.scalar.Scalar;
import ghidra.program.model.symbol.Reference;
import ghidra.program.model.symbol.ReferenceIterator;
import ghidra.program.model.symbol.ReferenceManager;
import ghidra.util.exception.CancelledException;

import java.io.IOException;
import java.math.BigInteger;
import java.nio.charset.StandardCharsets;
import java.nio.file.AtomicMoveNotSupportedException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.StandardCopyOption;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.HashSet;

public class StrapGhidra extends GhidraScript {
    private static String address(Address value) {
        return value == null ? null : "0x" + value.toString();
    }

    private static String escape(String value) {
        StringBuilder out = new StringBuilder();
        for (int i = 0; i < value.length(); i++) {
            char c = value.charAt(i);
            switch (c) {
                case '\"': out.append("\\\""); break;
                case '\\': out.append("\\\\"); break;
                case '\b': out.append("\\b"); break;
                case '\f': out.append("\\f"); break;
                case '\n': out.append("\\n"); break;
                case '\r': out.append("\\r"); break;
                case '\t': out.append("\\t"); break;
                default:
                    if (c < 0x20 || c > 0x7e) out.append(String.format("\\u%04x", (int)c));
                    else out.append(c);
            }
        }
        return out.toString();
    }

    private static String json(Object value) {
        if (value == null) return "null";
        if (value instanceof String) return "\"" + escape((String)value) + "\"";
        if (value instanceof Number || value instanceof Boolean) return value.toString();
        if (value instanceof Map) {
            StringBuilder out = new StringBuilder("{");
            boolean first = true;
            for (Object item : ((Map<?,?>)value).entrySet()) {
                Map.Entry<?,?> entry = (Map.Entry<?,?>)item;
                if (!first) out.append(',');
                first = false;
                out.append(json(entry.getKey().toString())).append(':').append(json(entry.getValue()));
            }
            return out.append('}').toString();
        }
        if (value instanceof Iterable) {
            StringBuilder out = new StringBuilder("[");
            boolean first = true;
            for (Object item : (Iterable<?>)value) {
                if (!first) out.append(',');
                first = false;
                out.append(json(item));
            }
            return out.append(']').toString();
        }
        return json(value.toString());
    }

    private static void publish(Path output, Map<String,Object> result) throws IOException {
        Path temp = output.resolveSibling(output.getFileName().toString() + ".tmp");
        Files.write(temp, (json(result) + "\n").getBytes(StandardCharsets.UTF_8));
        try {
            Files.move(temp, output, StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING);
        } catch (AtomicMoveNotSupportedException ex) {
            Files.move(temp, output, StandardCopyOption.REPLACE_EXISTING);
        }
    }

    private Address parseProgramAddress(String selector) throws Exception {
        String hex = selector.startsWith("0x") ? selector.substring(2) : selector;
        if (!hex.matches("[0-9a-fA-F]{1,16}")) throw new IllegalArgumentException("Invalid address");
        long offset = new BigInteger(hex, 16).longValue();
        return currentProgram.getAddressFactory().getDefaultAddressSpace().getAddress(offset);
    }

    private Map<String,Object> summary() {
        Map<String,Object> result = new LinkedHashMap<>();
        result.put("status", "complete");
        result.put("program_name", currentProgram.getName());
        result.put("executable_path", currentProgram.getExecutablePath());
        result.put("executable_format", currentProgram.getExecutableFormat());
        result.put("executable_sha256", currentProgram.getExecutableSHA256());
        result.put("executable_md5", currentProgram.getExecutableMD5());
        result.put("language", currentProgram.getLanguageID().getIdAsString());
        result.put("compiler_spec", currentProgram.getCompilerSpec().getCompilerSpecID().getIdAsString());
        result.put("image_base", address(currentProgram.getImageBase()));
        result.put("function_count", currentProgram.getFunctionManager().getFunctionCount());
        result.put("instruction_count", currentProgram.getListing().getNumInstructions());
        List<String> functions = new ArrayList<>();
        FunctionIterator iterator = currentProgram.getFunctionManager().getFunctions(true);
        while (iterator.hasNext() && functions.size() < 100 && !monitor.isCancelled()) {
            Function function = iterator.next();
            functions.add(function.getName() + "@" + address(function.getEntryPoint()));
        }
        result.put("function_sample", functions);
        result.put("read_only_query", true);
        return result;
    }

    private Function selectFunction(String selector) throws Exception {
        if (selector.matches("(0x)?[0-9a-fA-F]{1,16}")) {
            Address address = parseProgramAddress(selector);
            Function function = currentProgram.getFunctionManager().getFunctionAt(address);
            return function != null ? function : currentProgram.getFunctionManager().getFunctionContaining(address);
        }
        FunctionIterator iterator = currentProgram.getFunctionManager().getFunctions(true);
        Function match = null;
        while (iterator.hasNext() && !monitor.isCancelled()) {
            Function function = iterator.next();
            if (function.getName().equals(selector)) {
                if (match != null) throw new IllegalArgumentException("Function name is not unique; use its address");
                match = function;
            }
        }
        return match;
    }

    private Map<String,Object> missingFunctionDiagnostic(String selector) throws Exception {
        Map<String,Object> diagnostic = new LinkedHashMap<>();
        diagnostic.put("reconstruction_attempted", false);
        if (!selector.matches("(0x)?[0-9a-fA-F]{1,16}")) {
            diagnostic.put("reason", "name_not_indexed");
            return diagnostic;
        }
        Address candidate = parseProgramAddress(selector);
        MemoryBlock block = currentProgram.getMemory().getBlock(candidate);
        diagnostic.put("address", address(candidate));
        diagnostic.put("mapped", block != null);
        if (block == null) {
            diagnostic.put("reason", "address_not_mapped");
            return diagnostic;
        }
        boolean initialized = block.isInitialized();
        boolean executable = block.isExecute();
        boolean instructionAt = currentProgram.getListing().getInstructionAt(candidate) != null;
        boolean instructionContaining = currentProgram.getListing().getInstructionContaining(candidate) != null;
        diagnostic.put("initialized", initialized);
        diagnostic.put("executable", executable);
        diagnostic.put("instruction_at_address", instructionAt);
        diagnostic.put("instruction_containing_address", instructionContaining);
        if (!initialized) diagnostic.put("reason", "uninitialized_block");
        else if (!executable) diagnostic.put("reason", "non_executable_block");
        else if (instructionAt || instructionContaining) diagnostic.put("reason", "instruction_without_indexed_function");
        else diagnostic.put("reason", "no_indexed_instruction_or_function");
        return diagnostic;
    }

    private Map<String,Object> function(String selector, int maxChars) throws Exception {
        Map<String,Object> result = new LinkedHashMap<>();
        Function function = selectFunction(selector);
        result.put("selector", selector);
        result.put("read_only_query", true);
        if (function == null) {
            result.put("status", "not_found");
            result.put("lookup_diagnostic", missingFunctionDiagnostic(selector));
            return result;
        }
        result.put("status", "complete");
        result.put("name", function.getName());
        result.put("entry_point", address(function.getEntryPoint()));
        result.put("signature", function.getSignature().getPrototypeString());
        result.put("body", function.getBody().toString());
        result.put("char_offset", function.getEntryPoint().getOffset());
        DecompInterface decompiler = new DecompInterface();
        try {
            if (!decompiler.openProgram(currentProgram)) throw new IOException("Could not initialize decompiler");
            DecompileResults decompiled = decompiler.decompileFunction(function, 45, monitor);
            boolean complete = decompiled.decompileCompleted() && decompiled.getDecompiledFunction() != null;
            result.put("decompile_completed", complete);
            result.put("decompile_error", decompiled.getErrorMessage());
            String code = complete ? decompiled.getDecompiledFunction().getC() : "";
            result.put("decompiled_c", code.substring(0, Math.min(code.length(), maxChars)));
            result.put("decompiled_characters", code.length());
            result.put("truncated", code.length() > maxChars);
        } finally {
            decompiler.dispose();
        }
        return result;
    }

    private Map<String,Object> reconstruct(String selector, int maxBytes, int maxInstructions) throws Exception {
        Map<String,Object> result = new LinkedHashMap<>();
        result.put("selector", selector);
        result.put("read_only_query", true);
        result.put("mode", "reconstruct");

        Address candidate = parseProgramAddress(selector);
        MemoryBlock block = currentProgram.getMemory().getBlock(candidate);
        if (block == null) {
            result.put("status", "error");
            result.put("error_code", "ADDRESS_NOT_MAPPED");
            result.put("message", "Address is not mapped in any memory block");
            result.put("address", address(candidate));
            return result;
        }
        if (!block.isInitialized()) {
            result.put("status", "error");
            result.put("error_code", "UNINITIALIZED_BLOCK");
            result.put("message", "Memory block is not initialized");
            result.put("address", address(candidate));
            return result;
        }
        if (!block.isExecute()) {
            result.put("status", "error");
            result.put("error_code", "NON_EXECUTABLE_BLOCK");
            result.put("message", "Memory block is not executable");
            result.put("address", address(candidate));
            return result;
        }

        Instruction firstInsn = currentProgram.getListing().getInstructionAt(candidate);
        if (firstInsn == null) {
            result.put("status", "error");
            result.put("error_code", "NO_INSTRUCTION_AT_ADDRESS");
            result.put("message", "No instruction found at the specified address");
            result.put("address", address(candidate));
            return result;
        }

        // Check if there's already a function here
        Function existingFunction = currentProgram.getFunctionManager().getFunctionAt(candidate);
        if (existingFunction != null) {
            result.put("status", "complete");
            result.put("name", existingFunction.getName());
            result.put("entry_point", address(existingFunction.getEntryPoint()));
            result.put("char_offset", existingFunction.getEntryPoint().getOffset());
            result.put("signature", existingFunction.getSignature().getPrototypeString());
            result.put("body", existingFunction.getBody().toString());
            result.put("reconstructed", false);
            result.put("note", "Existing indexed function found at address");
            return result;
        }

        // Attempt prologue recognition and boundary analysis
        Map<String,Object> prologueInfo = analyzePrologue(candidate, maxInstructions);
        result.put("prologue", prologueInfo);

        // Determine function boundaries by walking instructions
        Map<String,Object> boundaryInfo = analyzeFunctionBoundaries(candidate, maxInstructions, maxBytes);
        result.put("boundary_analysis", boundaryInfo);

        // Attempt decompilation of the reconstructed region
        if ((Boolean) boundaryInfo.get("has_candidate_region")) {
            Address regionStart = (Address) boundaryInfo.get("region_start");
            Address regionEnd = (Address) boundaryInfo.get("region_end");
            Map<String,Object> decompileInfo = decompileRegion(regionStart, regionEnd, maxChars);
            result.put("decompilation", decompileInfo);
        }

        result.put("status", "complete");
        result.put("reconstructed", true);
        return result;
    }

    private Map<String,Object> analyzePrologue(Address start, int maxInstructions) throws Exception {
        Map<String,Object> result = new LinkedHashMap<>();
        List<Map<String,Object>> instructions = new ArrayList<>();
        Address current = start;
        int count = 0;

        while (current != null && count < maxInstructions && !monitor.isCancelled()) {
            Instruction insn = currentProgram.getListing().getInstructionAt(current);
            if (insn == null) break;
            Map<String,Object> insnInfo = new LinkedHashMap<>();
            insnInfo.put("address", address(insn.getAddress()));
            insnInfo.put("mnemonic", insn.getMnemonicString());
            insnInfo.put("operands", insn.getOpObjects(0) != null ? java.util.Arrays.toString(insn.getOpObjects(0)) : "[]");
            instructions.add(insnInfo);
            current = insn.getAddress().add(insn.getLength());
            count++;
        }
        result.put("instructions", instructions);
        result.put("instruction_count", instructions.size());

        // ARM64 prologue pattern recognition
        if (instructions.size() >= 5) {
            String m0 = (String) instructions.get(0).get("mnemonic");
            String m1 = (String) instructions.get(1).get("mnemonic");
            String m2 = (String) instructions.get(2).get("mnemonic");
            String m3 = (String) instructions.get(3).get("mnemonic");
            String m4 = (String) instructions.get(4).get("mnemonic");

            // Pattern 1: SUB SP, SP, #imm + STP X22,X21,[SP,#0x20] + STP X20,X19,[SP,#0x30] + STP X29,X30,[SP,#0x40] + ADD X29,SP,#0x40
            if (m0.equalsIgnoreCase("SUB") && m1.equalsIgnoreCase("STP") && m2.equalsIgnoreCase("STP") && m3.equalsIgnoreCase("STP") && m4.equalsIgnoreCase("ADD")) {
                result.put("recognized_pattern", "ARM64_STANDARD_FRAME_0x50");
                result.put("frame_size", 0x50);
                result.put("uses_frame_pointer", true);
            }
            // Pattern 2: SUB SP, SP, #0x150 + register saves
            else if (m0.equalsIgnoreCase("SUB") && m1.equalsIgnoreCase("STP")) {
                result.put("recognized_pattern", "ARM64_LARGE_FRAME");
                result.put("frame_size", "detected_at_runtime");
                result.put("uses_frame_pointer", true);
            }
            // Pattern 3: STP D9,D8,[SP,#-0x70]! (pre-decrement stack for SIMD registers)
            else if (m0.equalsIgnoreCase("STP") && ((String)instructions.get(0).get("operands")).contains("SP") && ((String)instructions.get(0).get("operands")).contains("-")) {
                result.put("recognized_pattern", "ARM64_SIMD_FRAME_PREDEC");
                result.put("uses_frame_pointer", false);
            }
        }

        return result;
    }

    private Map<String,Object> analyzeFunctionBoundaries(Address start, int maxInstructions, int maxBytes) throws Exception {
        Map<String,Object> result = new LinkedHashMap<>();
        Set<Address> visited = new HashSet<>();
        Address current = start;
        Address regionStart = start;
        Address regionEnd = start;
        int instructionCount = 0;
        int byteCount = 0;
        boolean hasReturn = false;
        boolean hasUnconditionalBranch = false;

        // Forward walk to find function end
        while (current != null && instructionCount < maxInstructions && byteCount < maxBytes && !monitor.isCancelled()) {
            if (!visited.add(current)) break; // Loop detected
            Instruction insn = currentProgram.getListing().getInstructionAt(current);
            if (insn == null) break;

            String mnemonic = insn.getMnemonicString().toUpperCase();
            int length = insn.getLength();
            byteCount += length;
            instructionCount++;
            regionEnd = current.add(length);

            // Check for return instructions
            if (mnemonic.equals("RET") || mnemonic.equals("RETAA") || mnemonic.equals("RETAB")) {
                hasReturn = true;
                break;
            }
            // Check for unconditional branch (tail call or jump)
            if (mnemonic.equals("B") || mnemonic.equals("BL") || mnemonic.equals("BLR")) {
                hasUnconditionalBranch = true;
                // For BL/BLR, continue to next instruction (fall-through)
                // For B, this might be a tail call or jump table
            }
            // Check for conditional branches - we continue but note them
            if (mnemonic.startsWith("B.") || mnemonic.equals("CBZ") || mnemonic.equals("CBNZ") || mnemonic.equals("TBZ") || mnemonic.equals("TBNZ")) {
                // Conditional branch - could be within function
            }

            current = current.add(length);
        }

        result.put("region_start", address(regionStart));
        result.put("region_end", address(regionEnd));
        result.put("instruction_count", instructionCount);
        result.put("byte_count", byteCount);
        result.put("has_return", hasReturn);
        result.put("has_unconditional_branch", hasUnconditionalBranch);
        result.put("has_candidate_region", instructionCount > 0 && byteCount > 0);
        result.put("analysis_limit_reached", instructionCount >= maxInstructions || byteCount >= maxBytes);

        return result;
    }

    private Map<String,Object> decompileRegion(Address start, Address end, int maxChars) throws Exception {
        Map<String,Object> result = new LinkedHashMap<>();
        // Create a temporary function-like object for decompilation
        // Note: We don't actually create a function in the database (read-only)
        // Instead, we use the decompiler on the address range
        DecompInterface decompiler = new DecompInterface();
        try {
            if (!decompiler.openProgram(currentProgram)) throw new IOException("Could not initialize decompiler");
            // Decompile the region by creating a synthetic function
            // Ghidra's decompiler can decompile a range of addresses
            // We'll use the listing directly
            StringBuilder codeBuilder = new StringBuilder();
            Address current = start;
            while (current.compareTo(end) < 0 && !monitor.isCancelled()) {
                Instruction insn = currentProgram.getListing().getInstructionAt(current);
                if (insn == null) break;
                codeBuilder.append(address(insn.getAddress())).append(": ").append(insn.toString()).append("\n");
                current = insn.getAddress().add(insn.getLength());
            }
            String disassembly = codeBuilder.toString();
            result.put("disassembly", disassembly.substring(0, Math.min(disassembly.length(), maxChars)));
            result.put("disassembly_characters", disassembly.length());
            result.put("truncated", disassembly.length() > maxChars);
            result.put("decompile_completed", false); // No full decompilation without creating function
            result.put("note", "Read-only mode: disassembly only. Full decompilation requires function creation.");
        } finally {
            decompiler.dispose();
        }
        return result;
    }

    private Map<String,Object> reference(Reference value, String direction) {
        Map<String,Object> result = new LinkedHashMap<>();
        result.put("direction", direction);
        result.put("from", address(value.getFromAddress()));
        result.put("to", address(value.getToAddress()));
        result.put("type", value.getReferenceType().toString());
        result.put("operand_index", value.getOperandIndex());
        result.put("source", value.getSource().toString());
        Function from = currentProgram.getFunctionManager().getFunctionContaining(value.getFromAddress());
        result.put("from_function", from == null ? null : from.getName());
        return result;
    }

    private Map<String,Object> xrefs(String selector, int limit, int offset) throws Exception {
        Address address = parseProgramAddress(selector);
        ReferenceManager manager = currentProgram.getReferenceManager();
        List<Map<String,Object>> rows = new ArrayList<>();
        int wanted = offset + limit;
        int seen = 0;
        boolean truncated = false;
        ReferenceIterator to = manager.getReferencesTo(address);
        while (to.hasNext() && !monitor.isCancelled()) {
            Reference value = to.next();
            if (seen >= offset && rows.size() < limit) rows.add(reference(value, "to_address"));
            seen++;
            if (seen >= wanted) { truncated = to.hasNext(); break; }
        }
        if (rows.size() < limit && !truncated) {
            Reference[] from = manager.getReferencesFrom(address);
            for (int index = 0; index < from.length && !monitor.isCancelled(); index++) {
                Reference value = from[index];
                if (seen >= offset && rows.size() < limit) rows.add(reference(value, "from_address"));
                seen++;
                if (seen >= wanted) { truncated = index + 1 < from.length; break; }
            }
        }
        Map<String,Object> result = new LinkedHashMap<>();
        result.put("status", "complete");
        result.put("address", address(address));
        result.put("offset", offset);
        result.put("references", rows);
        result.put("count", rows.size());
        result.put("truncated", truncated || rows.size() == limit);
        result.put("read_only_query", true);
        return result;
    }

    @Override
    public void run() throws Exception {
        String[] args = getScriptArgs();
        if (args.length < 2 || currentProgram == null) {
            throw new IllegalArgumentException("Expected fixed STRAP query arguments and an open program. Usage: <mode> <output_path> [selector] [limit] [offset]");
        }
        String mode = args[0];
        Path output = Path.of(args[1]);
        String selector = args.length > 2 ? args[2] : "";
        int limit = args.length > 3 ? Integer.parseInt(args[3]) : 0;
        int offset = args.length > 4 ? Integer.parseInt(args[4]) : 0;
        Map<String,Object> result;
        if (mode.equals("summary")) {
            result = summary();
        } else if (mode.equals("function") && args.length == 5 && limit >= 1000 && limit <= 40000) {
            result = function(selector, limit);
        } else if (mode.equals("reconstruct") && args.length == 5 && limit >= 100 && limit <= 10000 && offset >= 100 && offset <= 10000) {
            result = reconstruct(selector, offset, limit);
        } else if (mode.equals("xrefs") && args.length == 5 && limit >= 1 && limit <= 200 && offset >= 0) {
            result = xrefs(selector, limit, offset);
        } else {
            StringBuilder msg = new StringBuilder("Unsupported STRAP query: mode=").append(mode).append(", args=").append(args.length);
            if (mode.equals("function")) msg.append(" (function requires limit 1000-40000)");
            else if (mode.equals("reconstruct")) msg.append(" (reconstruct requires maxBytes 100-10000 as 4th arg, maxInstructions 100-10000 as 5th arg)");
            else if (mode.equals("xrefs")) msg.append(" (xrefs requires limit 1-200, offset >=0)");
            else if (mode.equals("summary")) msg.append(" (summary requires no additional args)");
            throw new IllegalArgumentException(msg.toString());
        }
        if (monitor.isCancelled()) throw new IOException("STRAP query cancelled");
        publish(output, result);
    }
}