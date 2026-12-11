// Shared byte-addressed memory model (one object, built by dma_env).
//  * dma_axi_slave serves AXI reads from it and applies AXI writes to it (frontdoor);
//  * dma_scoreboard snapshots SOURCE bytes at each start and compares DESTINATION bytes at
//    completion (CHK-COPY) through the backdoor;
//  * sequences fill source buffers through the backdoor (dma_base_seq::fill).
// Unwritten locations return a fixed address-dependent pattern, so distinct sources differ
// without being written first.
//
// Preload (+MEM_INIT=<file>): a $readmemh-like text file. Tokens are whitespace separated;
// "@<hex>" sets the byte address, every other token is one hex byte stored at the current
// address, which then increments. Text after "//" or "#" on a line is a comment. Example:
//   @10000000 de ad be ef   // 4 bytes at 0x1000_0000
// See tests/mem_init_example.hex.
class dma_mem_model extends uvm_object;
  `uvm_object_utils(dma_mem_model)

  bit [7:0]    mem [bit [31:0]];
  int unsigned n_preloaded;          // bytes stored by load()

  function new(string name = "dma_mem_model"); super.new(name); endfunction

  function bit [7:0] rd_byte(bit [31:0] a);
    if (mem.exists(a)) return mem[a];
    return a[7:0] ^ a[15:8] ^ a[23:16] ^ 8'hA5;
  endfunction

  function bit [31:0] rd_word(bit [31:0] a);   // word containing a (a[1:0] ignored)
    bit [31:0] w;
    for (int i = 0; i < 4; i++) w[i*8 +: 8] = rd_byte({a[31:2], 2'b00} + i);
    return w;
  endfunction

  function void wr_byte(bit [31:0] a, bit [7:0] d); mem[a] = d; endfunction

  // Returns 0 if the file cannot be opened or holds a malformed token.
  function bit load(string file);
    int        fd;
    string     line, tok;
    bit [31:0] addr;
    int        lineno;
    fd = $fopen(file, "r");
    if (fd == 0) begin `uvm_error("MEM-INIT", $sformatf("cannot open %s", file)) return 0; end
    addr = 0; lineno = 0;
    while ($fgets(line, fd)) begin
      int i;
      lineno++;
      i = 0;
      while (i < line.len()) begin
        byte ch = line[i];
        if (ch == "#" || (ch == "/" && i + 1 < line.len() && line[i+1] == "/")) break;   // comment
        if (ch == " " || ch == "\t" || ch == "\n" || ch == "\r") begin i++; continue; end
        tok = "";
        while (i < line.len() && !(line[i] inside {" ", "\t", "\n", "\r"})) begin tok = {tok, string'(line[i])}; i++; end
        if (tok[0] == "@") addr = tok.substr(1, tok.len() - 1).atohex();
        else if (tok.len() <= 2 && is_hex(tok)) begin mem[addr] = 8'(tok.atohex()); addr++; n_preloaded++; end
        else begin
          `uvm_error("MEM-INIT", $sformatf("%s:%0d: '%s' is not @<hex address> or a hex byte", file, lineno, tok))
          $fclose(fd); return 0;
        end
      end
    end
    $fclose(fd);
    `uvm_info("MEM-INIT", $sformatf("preloaded %0d bytes from %s", n_preloaded, file), UVM_LOW)
    return 1;
  endfunction

  static function bit is_hex(string s);
    foreach (s[i]) if (!(s[i] inside {["0":"9"], ["a":"f"], ["A":"F"]})) return 0;
    return s.len() > 0;
  endfunction
endclass
