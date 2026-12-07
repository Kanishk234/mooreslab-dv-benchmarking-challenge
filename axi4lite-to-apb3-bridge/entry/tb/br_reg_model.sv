// br_reg_model.sv - UVM register model (uvm_reg) of the bridge control block, MAS §9.2-§9.6.
//
// Six 32-bit registers at 0x000-0x014 of the control-block region (§9.1). Access policies and
// reset values are taken from the MAS register table and the IP-XACT file
// axi2apb_bridge_registers.xml (field names as in the XML; RSVD fields are left unmodelled,
// so they read 0 and ignore writes):
//
//   0x000 ID        RO  0xA2B3_0001                       (§9.3)
//   0x004 CTRL      RW  ENABLE[0] = 1, TO_EN[1] = 0       (§9.4)
//   0x008 TIMEOUT   RW  TO_CYCLES[15:0] = 0x1000          (§9.4)
//   0x00C STATUS    RO  BUSY[0], LAST_ERR_VALID[1], LAST_ERR_CODE[3:2]   (§9.5)
//   0x010 ERR_ADDR  RO  32'h0                             (§9.6)
//   0x014 ERR_INFO  RO  {TIMEOUT, DECODE_ERR, APB_PSLVERR, IS_WRITE}[3:0] (§9.6)
//
// br_predictor holds its register state in this model: an AXI write is applied with
// uvm_reg::predict(UVM_PREDICT_WRITE), so the field access policies decide which bits change
// (RO and reserved bits ignore writes, byte enables come from WSTRB); a read returns the
// mirrored value; error recording updates the RO status fields with UVM_PREDICT_DIRECT, since
// the hardware, not the bus, writes them. The model has no bus adapter: it is driven by the
// scoreboard's observed transactions (passive mirror), not used to generate stimulus.

class br_reg_id extends uvm_reg;
  `uvm_object_utils(br_reg_id)
  rand uvm_reg_field ID_VALUE;
  function new(string name = "ID"); super.new(name, 32, UVM_NO_COVERAGE); endfunction
  virtual function void build();
    ID_VALUE = uvm_reg_field::type_id::create("ID_VALUE");
    ID_VALUE.configure(this, 32, 0, "RO", 0, 32'hA2B3_0001, 1, 0, 1);
  endfunction
endclass

class br_reg_ctrl extends uvm_reg;
  `uvm_object_utils(br_reg_ctrl)
  rand uvm_reg_field ENABLE, TO_EN;
  function new(string name = "CTRL"); super.new(name, 32, UVM_NO_COVERAGE); endfunction
  virtual function void build();
    ENABLE = uvm_reg_field::type_id::create("ENABLE");
    TO_EN  = uvm_reg_field::type_id::create("TO_EN");
    ENABLE.configure(this, 1, 0, "RW", 0, 1'b1, 1, 1, 0);
    TO_EN.configure (this, 1, 1, "RW", 0, 1'b0, 1, 1, 0);
  endfunction
endclass

class br_reg_timeout extends uvm_reg;
  `uvm_object_utils(br_reg_timeout)
  rand uvm_reg_field TO_CYCLES;
  function new(string name = "TIMEOUT"); super.new(name, 32, UVM_NO_COVERAGE); endfunction
  virtual function void build();
    TO_CYCLES = uvm_reg_field::type_id::create("TO_CYCLES");
    TO_CYCLES.configure(this, 16, 0, "RW", 0, 16'h1000, 1, 1, 0);   // byte lanes 0 and 1 individually
  endfunction
endclass

class br_reg_status extends uvm_reg;
  `uvm_object_utils(br_reg_status)
  uvm_reg_field BUSY, LAST_ERR_VALID, LAST_ERR_CODE;
  function new(string name = "STATUS"); super.new(name, 32, UVM_NO_COVERAGE); endfunction
  virtual function void build();
    BUSY           = uvm_reg_field::type_id::create("BUSY");
    LAST_ERR_VALID = uvm_reg_field::type_id::create("LAST_ERR_VALID");
    LAST_ERR_CODE  = uvm_reg_field::type_id::create("LAST_ERR_CODE");
    BUSY.configure          (this, 1, 0, "RO", 1, 1'b0, 1, 0, 0);   // volatile: live transaction flag
    LAST_ERR_VALID.configure(this, 1, 1, "RO", 1, 1'b0, 1, 0, 0);
    LAST_ERR_CODE.configure (this, 2, 2, "RO", 1, 2'b00, 1, 0, 0);
  endfunction
endclass

class br_reg_err_addr extends uvm_reg;
  `uvm_object_utils(br_reg_err_addr)
  uvm_reg_field ADDR;
  function new(string name = "ERR_ADDR"); super.new(name, 32, UVM_NO_COVERAGE); endfunction
  virtual function void build();
    ADDR = uvm_reg_field::type_id::create("ADDR");
    ADDR.configure(this, 32, 0, "RO", 1, 32'h0, 1, 0, 1);
  endfunction
endclass

class br_reg_err_info extends uvm_reg;
  `uvm_object_utils(br_reg_err_info)
  uvm_reg_field IS_WRITE, APB_PSLVERR, DECODE_ERR, TIMEOUT;
  function new(string name = "ERR_INFO"); super.new(name, 32, UVM_NO_COVERAGE); endfunction
  virtual function void build();
    IS_WRITE    = uvm_reg_field::type_id::create("IS_WRITE");
    APB_PSLVERR = uvm_reg_field::type_id::create("APB_PSLVERR");
    DECODE_ERR  = uvm_reg_field::type_id::create("DECODE_ERR");
    TIMEOUT     = uvm_reg_field::type_id::create("TIMEOUT");
    IS_WRITE.configure   (this, 1, 0, "RO", 1, 1'b0, 1, 0, 0);
    APB_PSLVERR.configure(this, 1, 1, "RO", 1, 1'b0, 1, 0, 0);
    DECODE_ERR.configure (this, 1, 2, "RO", 1, 1'b0, 1, 0, 0);
    TIMEOUT.configure    (this, 1, 3, "RO", 1, 1'b0, 1, 0, 0);
  endfunction
endclass

class br_reg_block extends uvm_reg_block;
  `uvm_object_utils(br_reg_block)
  rand br_reg_id       ID;
  rand br_reg_ctrl     CTRL;
  rand br_reg_timeout  TIMEOUT;
  br_reg_status        STATUS;
  br_reg_err_addr      ERR_ADDR;
  br_reg_err_info      ERR_INFO;

  function new(string name = "br_reg_block"); super.new(name, UVM_NO_COVERAGE); endfunction

  virtual function void build();
    default_map = create_map("csr_map", 0, 4, UVM_LITTLE_ENDIAN, 1);
    ID       = br_reg_id::type_id::create("ID");             ID.configure(this);       ID.build();
    CTRL     = br_reg_ctrl::type_id::create("CTRL");         CTRL.configure(this);     CTRL.build();
    TIMEOUT  = br_reg_timeout::type_id::create("TIMEOUT");   TIMEOUT.configure(this);  TIMEOUT.build();
    STATUS   = br_reg_status::type_id::create("STATUS");     STATUS.configure(this);   STATUS.build();
    ERR_ADDR = br_reg_err_addr::type_id::create("ERR_ADDR"); ERR_ADDR.configure(this); ERR_ADDR.build();
    ERR_INFO = br_reg_err_info::type_id::create("ERR_INFO"); ERR_INFO.configure(this); ERR_INFO.build();
    default_map.add_reg(ID,       'h000, "RO");
    default_map.add_reg(CTRL,     'h004, "RW");
    default_map.add_reg(TIMEOUT,  'h008, "RW");
    default_map.add_reg(STATUS,   'h00C, "RO");
    default_map.add_reg(ERR_ADDR, 'h010, "RO");
    default_map.add_reg(ERR_INFO, 'h014, "RO");
    lock_model();
  endfunction
endclass
