//
// sdram
// Copyright (c) 2015-2019 Sorgelig
//
// Some parts of SDRAM code used from project:
// http://hamsterworks.co.nz/mediawiki/index.php/Simple_SDRAM_Controller
//
// This source file is free software: you can redistribute it and/or modify
// it under the terms of the GNU General Public License as published
// by the Free Software Foundation, either version 3 of the License, or
// (at your option) any later version. 
//
// This source file is distributed in the hope that it will be useful,
// but WITHOUT ANY WARRANTY; without even the implied warranty of 
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the 
// GNU General Public License for more details.
//
// You should have received a copy of the GNU General Public License 
// along with this program.  If not, see <http://www.gnu.org/licenses/>.

module sdram
(
	input             init,        // reset to initialize RAM
	input             clk,         // clock ~100MHz
	input             linked,      // FES: share access fairly during linked play
	input             clk_capture, // FES: clk's rate, later: the DQ pins' registers take the read words on it

	inout      [15:0] SDRAM_DQ,    // 16 bit bidirectional data bus (FES: a net driven from dq_out; Quartus Pro drives no inout procedurally)
	output reg [12:0] SDRAM_A,     // 13 bit multiplexed address bus
	output            SDRAM_DQML,  // two byte masks
	output            SDRAM_DQMH,  // 
	output reg  [1:0] SDRAM_BA,    // two banks
	output            SDRAM_nCS,   // a single chip select
	output            SDRAM_nWE,   // write enable
	output            SDRAM_nRAS,  // row address select
	output            SDRAM_nCAS,  // columns address select
	output            SDRAM_CKE,   // clock enable
	output            SDRAM_CLK,   // clock for chip

	input      [26:1] ch1_addr,    // 25 bit address for 8bit mode. addr[0] = 0 for 16bit mode for correct operations.
	output reg [63:0] ch1_dout,    // data output to cpu
	input      [15:0] ch1_din,     // data input from cpu
	input             ch1_req,     // request
	input             ch1_rnw,     // 1 - read, 0 - write
	output reg        ch1_ready,
	
	input      [26:1] ch2_addr,    // 25 bit address for 8bit mode. addr[0] = 0 for 16bit mode for correct operations.
	output reg [31:0] ch2_dout,    // data output to cpu
	input      [31:0] ch2_din,     // data input from cpu
	input             ch2_req,     // request
	input             ch2_rnw,     // 1 - read, 0 - write
	output reg        ch2_ready,

	input      [24:1] ch3_addr,
	output reg [15:0] ch3_dout,
	input      [15:0] ch3_din,
	input             ch3_req,
	input             ch3_rnw,
	output reg        ch3_ready
);

assign SDRAM_nCS  = chip;
assign SDRAM_nRAS = command[2];
assign SDRAM_nCAS = command[1];
assign SDRAM_nWE  = command[0];
assign SDRAM_CKE  = 1;
assign {SDRAM_DQMH,SDRAM_DQML} = SDRAM_A[12:11];

// FES: the registered write word and its enable, as upstream's SDRAM_DQ <= 'Z / data.
reg [15:0] dq_out;
reg        dq_oe = 0;
assign SDRAM_DQ = dq_oe ? dq_out : 16'hZZZZ;

// FES: init is the PLL's lock, asynchronous to clk: two registers take it
// into clk before the controller uses it (fes/port.sdc cuts the path into the
// first).
reg [1:0] init_sync = 2'b11;
always @(posedge clk) init_sync <= {init_sync[0], init};


// Burst length = 4
localparam BURST_LENGTH        = 4;
localparam BURST_CODE          = (BURST_LENGTH == 8) ? 3'b011 : (BURST_LENGTH == 4) ? 3'b010 : (BURST_LENGTH == 2) ? 3'b001 : 3'b000;  // 000=1, 001=2, 010=4, 011=8
localparam ACCESS_TYPE         = 1'b0;     // 0=sequential, 1=interleaved
localparam CAS_LATENCY         = 3'd3;     // 2 for < 100MHz, 3 for >100MHz (FES: 3: the core's clock is 100.66 MHz, and the DE25's chips have no CAS 2 read window there; each word is taken a clock later than upstream's)
localparam OP_MODE             = 2'b00;    // only 00 (standard operation) allowed
localparam NO_WRITE_BURST      = 1'b1;     // 0= write burst enabled, 1=only single access write
localparam MODE                = {3'b000, NO_WRITE_BURST, OP_MODE, CAS_LATENCY, ACCESS_TYPE, BURST_CODE};
localparam EXT_MODE            = 13'd0;    // FES: the DE25 chips' extended mode register: full drive strength, all banks refreshed

localparam sdram_startup_cycles= 14'd12100;// 100us, plus a little more, @ 100MHz
localparam cycles_per_refresh  = 14'd780;  // (64000*100)/8192-1 Calc'd as (64ms @ 100MHz)/8192 rose
localparam startup_refresh_max = 14'b11111111111111;

// SDRAM commands
wire [2:0] CMD_NOP             = 3'b111;
wire [2:0] CMD_ACTIVE          = 3'b011;
wire [2:0] CMD_READ            = 3'b101;
wire [2:0] CMD_WRITE           = 3'b100;
wire [2:0] CMD_PRECHARGE       = 3'b010;
wire [2:0] CMD_AUTO_REFRESH    = 3'b001;
wire [2:0] CMD_LOAD_MODE       = 3'b000;

reg [13:0] refresh_count = startup_refresh_max - sdram_startup_cycles;
reg  [2:0] command;
reg        chip;

localparam STATE_STARTUP = 0;
localparam STATE_WAIT    = 1;
localparam STATE_RW1     = 2;
localparam STATE_RW2     = 3;
localparam STATE_IDLE    = 4;
localparam STATE_IDLE_1  = 5;
localparam STATE_IDLE_2  = 6;
localparam STATE_IDLE_3  = 7;
localparam STATE_IDLE_4  = 8;
localparam STATE_IDLE_5  = 9;
localparam STATE_RFSH    = 10;
localparam STATE_IDLE_6  = 11; // FES: one more clock after a read (see STATE_RW1)
localparam STATE_IDLE_7  = 12; // FES: and one more after a refresh

// FES: the chips' row timing (IS42VM16320G-6, 9.93 ns a clock). ACTIVE to READ or
// WRITE takes 2 clocks (tRCD 18 ns), ACTIVE to ACTIVE 7 (tRC 60 ns), the last word
// of a write to ACTIVE or a refresh 4 (tWR 15 ns and tRP 18 ns, by auto-precharge),
// and a refresh 9 (tRFC 80 ns). Upstream leaves 6, 3 and 7, and refreshes 2 clocks
// after a write's last word, while its row is still closing.
//
// A refresh that is due goes behind a read of the cartridge (channel 1): its row is
// closed by then, and the core takes longest to ask again. Behind a read of work RAM
// the write of the same word may follow at once. If no such read comes, the refresh
// goes when a second one is due.
reg cart_read = 0;

// FES: at module scope, where Quartus Pro keeps its initial value (Warning 16754).
reg  [3:0] state = STATE_STARTUP;

// FES: the read word comes through the shell's capture, whose registers sit in
// the DQ pins, not from a register in the fabric. dq_reg changes on clk's
// falling edge, half a clock later than upstream's, and the registers below take
// it on the same edge as before.
wire [15:0] dq_reg;
fes_sdram_capture #(.FALLING(1)) dq_capture
(
	.capture_clock(clk_capture),
	.clock(clk),
	.SDRAM_DQ(SDRAM_DQ),
	.data(dq_reg)
);

// Both linked pairs can saturate their channel. Rotate only on an
// actual grant, so the battery transfer cannot be starved. Solo keeps
// the original cartridge, work RAM, backup priority. Refresh wins first.
reg ch1_rq = 0, ch2_rq = 0, ch3_rq = 0;
reg [1:0] next_channel = 0;
reg [1:0] grant;
always @* begin
	case(linked ? next_channel : 2'd0)
		1: grant = ch2_rq ? 1 : ch3_rq ? 2 : 0;
		2: grant = ch3_rq ? 2 : ch1_rq ? 0 : 1;
		default: grant = ch1_rq ? 0 : ch2_rq ? 1 : 2;
	endcase
end

always @(posedge clk) begin
	reg [CAS_LATENCY+BURST_LENGTH:0] data_ready_delay1, data_ready_delay2, data_ready_delay3;

	reg        saved_wr;
	reg [12:0] cas_addr;
	reg [31:0] saved_data;

	reg [1:0] ch;

	ch1_rq <= ch1_rq | ch1_req;
	ch2_rq <= ch2_rq | ch2_req;
	ch3_rq <= ch3_rq | ch3_req;

	ch1_ready <= 0;
	ch2_ready <= 0;
	ch3_ready <= 0;

	refresh_count <= refresh_count+1'b1;

	data_ready_delay1 <= data_ready_delay1>>1;
	data_ready_delay2 <= data_ready_delay2>>1;
	data_ready_delay3 <= data_ready_delay3>>1;

	if(data_ready_delay1[3]) ch1_dout[15:00] <= dq_reg;
	if(data_ready_delay1[2]) ch1_dout[31:16] <= dq_reg;
	if(data_ready_delay1[1]) ch1_dout[47:32] <= dq_reg;
	if(data_ready_delay1[0]) ch1_dout[63:48] <= dq_reg;
	if(data_ready_delay1[1]) ch1_ready <= 1;

	if(data_ready_delay2[3]) ch2_dout[15:00] <= dq_reg;
	if(data_ready_delay2[2]) ch2_dout[31:16] <= dq_reg;
	if(data_ready_delay2[2]) ch2_ready <= 1;

	if(data_ready_delay3[3]) ch3_dout[07:00] <= dq_reg[7:0];
	if(data_ready_delay3[1]) ch3_dout[15:08] <= dq_reg[7:0];
	if(data_ready_delay3[1]) ch3_ready <= 1;

	dq_oe <= 0; // FES

	command <= CMD_NOP;
	case (state)
		STATE_STARTUP: begin
			SDRAM_A    <= 0;
			SDRAM_BA   <= 0;

			if (refresh_count == (startup_refresh_max-64)) chip <= 0;
			if (refresh_count == (startup_refresh_max-32)) chip <= 1;

			// All the commands during the startup are NOPS, except these
			if (refresh_count == startup_refresh_max-63 || refresh_count == startup_refresh_max-31) begin
				// ensure all rows are closed
				command     <= CMD_PRECHARGE;
				SDRAM_A[10] <= 1;  // all banks
				SDRAM_BA    <= 2'b00;
			end
			if (refresh_count == startup_refresh_max-55 || refresh_count == startup_refresh_max-23) begin
				// these refreshes need to be at least tRFC apart (FES: 80 ns, 9 clocks, upstream 8)
				command     <= CMD_AUTO_REFRESH;
			end
			if (refresh_count == startup_refresh_max-46 || refresh_count == startup_refresh_max-14) begin
				command     <= CMD_AUTO_REFRESH;
			end
			if (refresh_count == startup_refresh_max-37 || refresh_count == startup_refresh_max-5) begin
				// Now load the mode register
				command     <= CMD_LOAD_MODE;
				SDRAM_A     <= MODE;
			end
			if (refresh_count == startup_refresh_max-34 || refresh_count == startup_refresh_max-2) begin
				// FES: and the extended one (BA = 2). The chip gives no value for
				// it after power-on, and it sets how strongly the chip drives DQ.
				command     <= CMD_LOAD_MODE;
				SDRAM_A     <= EXT_MODE;
				SDRAM_BA    <= 2'b10;
			end

			if (!refresh_count) begin
				state   <= STATE_IDLE;
				refresh_count <= 0;
			end
		end

		STATE_IDLE_7: state <= STATE_IDLE_6; // FES
		STATE_IDLE_6: state <= STATE_IDLE_5; // FES
		STATE_IDLE_5: state <= STATE_IDLE_4;
		STATE_IDLE_4: state <= STATE_IDLE_3;
		STATE_IDLE_3: state <= STATE_IDLE_2;
		STATE_IDLE_2: state <= STATE_IDLE_1;
		STATE_IDLE_1: begin
			state      <= STATE_IDLE;
			cart_read  <= 0; // FES
			// mask possible refresh to reduce colliding.
			if (cart_read && refresh_count > cycles_per_refresh) begin // FES: only here, or from STATE_IDLE
				//------------------------------------------------------------------------
				//-- Start the refresh cycle. 
				//-- This tasks tRFC (66ns), so 7 idle cycles are needed @ 120MHz
				//------------------------------------------------------------------------
				state    <= STATE_RFSH;
				command  <= CMD_AUTO_REFRESH;
				refresh_count <= refresh_count - cycles_per_refresh + 1'd1;
				chip     <= 0;
			end
		end

		STATE_RFSH: begin
			state    <= STATE_IDLE_7; // FES: 9 clocks from the first chip's refresh to the next command, upstream 7 (the DE25 has no second chip for a port)
			command  <= CMD_AUTO_REFRESH;
			chip     <= 1;
		end

		STATE_IDLE: begin
			if (refresh_count > (cycles_per_refresh << 1)) begin
				// Priority is to issue a refresh if one is outstanding
				// FES: from here, where every row is closed (upstream went to STATE_IDLE_1 for it)
				state    <= STATE_RFSH;
				command  <= CMD_AUTO_REFRESH;
				refresh_count <= refresh_count - cycles_per_refresh + 1'd1;
				chip     <= 0;
			end
			else if(ch1_rq && grant == 0) begin
				next_channel <= 1;
				{cas_addr[12:9],SDRAM_BA,SDRAM_A,cas_addr[8:0]} <= {2'b00, 1'b1, ch1_addr[25:1]};
				chip       <= ch1_addr[26];
				saved_data <= ch1_din;
				saved_wr   <= ~ch1_rnw;
				ch         <= 0;
				ch1_rq     <= 0;
				command    <= CMD_ACTIVE;
				state      <= STATE_WAIT;
			end
			else if(ch2_rq && grant == 1) begin
				next_channel <= 2;
				{cas_addr[12:9],SDRAM_BA,SDRAM_A,cas_addr[8:0]} <= {2'b00, ch2_rnw, ch2_addr[25:1]};
				chip       <= ch2_addr[26];
				saved_data <= ch2_din;
				saved_wr   <= ~ch2_rnw;
				ch         <= 1;
				ch2_rq     <= 0;
				command    <= CMD_ACTIVE;
				state      <= STATE_WAIT;
			end
			else if(ch3_rq && grant == 2) begin
				next_channel <= 0;
				{cas_addr[12:9],SDRAM_BA,SDRAM_A,cas_addr[8:0]} <= {2'b00, ch3_rnw, ch3_addr[23:1], 2'b00};
				chip       <= ch3_addr[24];
				saved_data <= {8'hFF, ch3_din[15:8], 8'hFF, ch3_din[7:0]};
				saved_wr   <= ~ch3_rnw;
				ch         <= 2;
				ch3_rq     <= 0;
				command    <= CMD_ACTIVE;
				state      <= STATE_WAIT;
			end
		end

		STATE_WAIT: state <= STATE_RW1;
		STATE_RW1: begin
			SDRAM_A <= cas_addr;
			if(saved_wr) begin
				command  <= CMD_WRITE;
				dq_out   <= saved_data[15:0]; // FES
				dq_oe    <= 1;
				if(!ch) begin
					ch1_ready  <= 1;
					state <= STATE_IDLE_2;
				end
				else begin
					state <= STATE_RW2;
				end
			end
			else begin
				command <= CMD_READ;
				cart_read <= !ch; // FES
				// FES: at CAS 3 the burst's last word leaves the chip a clock
				// later than at CAS 2. One more idle clock keeps upstream's one
				// clock between the last read word and a following WRITE's data,
				// so the chip and the FPGA never drive DQ together.
				state   <= STATE_IDLE_6;
				     if(ch == 0) data_ready_delay1[CAS_LATENCY+BURST_LENGTH] <= 1;
				else if(ch == 1) data_ready_delay2[CAS_LATENCY+BURST_LENGTH] <= 1;
				else             data_ready_delay3[CAS_LATENCY+BURST_LENGTH] <= 1;
			end
		end

		STATE_RW2: begin
			if(ch == 1) begin
				state       <= STATE_IDLE_3; // FES: a clock more than upstream's
				SDRAM_A[10] <= 1;
				SDRAM_A[0]  <= 1;
				command     <= CMD_WRITE;
				dq_out      <= saved_data[31:16]; // FES
				dq_oe       <= 1;
				ch2_ready   <= 1;
			end
			else begin
				state       <= STATE_IDLE_3; // FES: a clock more than upstream's
				SDRAM_A[10] <= 1;
				SDRAM_A[1]  <= 1;
				command     <= CMD_WRITE;
				dq_out      <= saved_data[31:16]; // FES
				dq_oe       <= 1;
				ch3_ready   <= 1;
			end
		end
	endcase

	if (init_sync[1]) begin // FES: the synchronised lock
		state <= STATE_STARTUP;
		refresh_count <= startup_refresh_max - sdram_startup_cycles;
		next_channel <= 0;
		cart_read <= 0;
	end
end

altddio_out
#(
	.extend_oe_disable("OFF"),
	.intended_device_family("Cyclone V"),
	.invert_output("OFF"),
	.lpm_hint("UNUSED"),
	.lpm_type("altddio_out"),
	.oe_reg("UNREGISTERED"),
	.power_up_high("OFF"),
	.width(1)
)
sdramclk_ddr
(
	.datain_h(1'b0),
	.datain_l(1'b1),
	.outclock(clk),
	.dataout(SDRAM_CLK),
	.aclr(1'b0),
	.aset(1'b0),
	.oe(1'b1),
	.outclocken(1'b1),
	.sclr(1'b0),
	.sset(1'b0)
);

endmodule
