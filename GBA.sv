//============================================================================
//  GBA
//  Copyright (C) 2019 Robert Peip
//
//  Port to MiSTer
//  Copyright (C) 2019 Sorgelig
//
//  This program is free software; you can redistribute it and/or modify it
//  under the terms of the GNU General Public License as published by the Free
//  Software Foundation; either version 2 of the License, or (at your option)
//  any later version.
//
//  This program is distributed in the hope that it will be useful, but WITHOUT
//  ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or
//  FITNESS FOR A PARTICULAR PURPOSE.  See the GNU General Public License for
//  more details.
//
//  You should have received a copy of the GNU General Public License along
//  with this program; if not, write to the Free Software Foundation, Inc.,
//  51 Franklin Street, Fifth Floor, Boston, MA 02110-1301 USA.
//============================================================================

module emu
(
	`include "sys/emu_ports.vh"
);

// FES: Quartus Pro requires a net or variable to be declared before its first
// use; a net named in a port connection before its declaration stays a 1-bit
// implicit net and its later assignment is dropped (Warning 16746). These are
// upstream's declarations, moved up from where they were.
wire  [1:0] buttons;
wire [63:0] status;
reg code_download, bios_download, cart_download;
reg sram_quirk = 0;
reg memory_remap_quirk = 0;
reg gpio_quirk = 0;
reg tilt_quirk = 0;
reg solar_quirk = 0;
reg sprite_quirk = 0;
wire [26:2] sdram_addr;
wire [31:0] sdram_dout1;
wire [31:0] sdram_dout2;
wire sdram_ack;
wire        sdram_req;
wire [25:2] bus_addr;
wire [31:0] bus_din;
wire [31:0] bus_dout;
wire bus_ack;
wire        bus_rd, bus_req;
wire [31:0] sdr_sdram_dout1, sdr_sdram_dout2, sdr_bus_dout;
wire [15:0] sdr_bram_din;
wire        sdr_sdram_ack, sdr_bus_ack, sdr_bram_ack;
reg        romwr_busy = 0;
reg        rom_wr = 0;
reg [26:0] rom_addr;
reg [15:0] rom_dout;
wire ss_req;
reg  ss_ack = 0;
wire [15:0] bram_dout;
wire [15:0] bram_buff_out;
reg [7:0] bram_addr;
reg bram_req;
wire [15:0] pixel_addr;
wire [17:0] pixel_data;
wire        pixel_we;
reg  [15:0] px_addr; // FES: a variable (assigned procedurally)
reg  [17:0] rgb;
reg hold_reset, force_pause;
reg [2:0] shadercolors;
reg [1:0] desatcolors;
reg  bk_pending  = 0;
reg  bk_loading  = 0;
wire extra_data_addr;
reg [8:0] save_sz;
reg  bk_state  = 0;
reg [127:0] gg_code;
reg gg_valid;
reg gg_reset;
reg ioctl_download_1;
wire gg_active;

assign ADC_BUS  = 'Z;
assign {UART_RTS, UART_TXD, UART_DTR} = 0;
assign USER_OUT = '1;

assign AUDIO_S   = 1;
assign AUDIO_MIX = status[8:7];

assign LED_USER    = cart_download | bk_pending;
assign LED_DISK    = 0;
assign LED_POWER   = 0;
assign BUTTONS     = 0;
assign VGA_SCALER  = 0;
assign VGA_DISABLE = 0;
assign HDMI_FREEZE = 0;
assign HDMI_BLACKOUT = 0;
assign HDMI_BOB_DEINT = 0;

assign {SD_SCK, SD_MOSI, SD_CS} = 'Z;

// FES: no 2x resolution framebuffer: it lives in DDRAM, which the shell does
// not offer yet, and the shell builds no MISTER_FB ports.


///////////////////////  CLOCK/RESET  ///////////////////////////////////

wire pll_locked;
wire clk_sys;
wire clk_sdram_read; // FES: clk_sys 7.4 ns later: the SDRAM's words are taken at the pins on it

pll pll
(
	.refclk(CLK_50M),
	.rst(0),
	.outclk_0(clk_sys),
	.outclk_1(CLK_VIDEO),
	.outclk_2(clk_sdram_read), // FES
	.locked(pll_locked)
);

// FES: latch the link setting on cartridge load. Changing an option in
// play must never change the address map or move the battery save.
localparam LINK_OFF = 2'd0, LINK_SINGLE = 2'd1, LINK_TWIN = 2'd2;
localparam integer CHILD_BASE = 9437184; // 36 MiB, in 32-bit words
reg [1:0] link_mode = LINK_OFF;
reg clear_child = 0;
wire linked = link_mode != LINK_OFF;
wire twin = link_mode == LINK_TWIN;
wire reset = RESET | buttons[1] | status[0] | cart_download | bk_loading | hold_reset | clear_child;
wire run_gba = !reset && !romwr_busy;
wire [21:0] cable_a, cable_b;
wire [15:0] joy_b, analog_b;
wire [15:0] audio_bl, audio_br;
wire [15:0] pixel_addr_b;
wire [15:0] blend_addr;
wire [14:0] blend_data, blend_previous;
wire blend_write;
wire [17:0] pixel_data_b;
wire pixel_we_b;
wire [24:0] cart_addr_b;
wire cart_req_b, cart_ack_b;
wire [23:0] work_addr_b;
wire [31:0] work_data_b;
wire work_read_b, work_req_b, work_ack_b;
wire ss_req_b;
reg ss_ack_b = 0;
always @(posedge clk_sys) ss_ack_b <= ss_req_b;

always @(posedge clk_sys) begin
	if (cart_download) begin
		case (status[44:43])
			LINK_SINGLE: link_mode <= LINK_SINGLE;
			LINK_TWIN:   link_mode <= LINK_TWIN;
			default:     link_mode <= LINK_OFF;
		endcase
	end
end

////////////////////////////  HPS I/O  //////////////////////////////////

// Status Bit Map: (0..31 => "O", 32..63 => "o")
// 0         1         2         3          4         5         6
// 01234567890123456789012345678901 23456789012345678901234567890123
// 0123456789ABCDEFGHIJKLMNOPQRSTUV 0123456789ABCDEFGHIJKLMNOPQRSTUV
// X XXXXXXXXXRXXXXXXXXXXXXXXXXXXXX XXXXXXXXXXXX

`include "build_id.v"
parameter CONF_STR = {
	"GBA;;", // FES: no savestate memory (it lives in DDRAM)
	"FS,GBA;", // FES: the ROM comes through ioctl into SDRAM, not loaded into DDRAM
	"-;",
	"O[44:43],Link on next load,Off,Single Pak (BIOS),Same Pak (P2 temporary);", // FES
	"O[45],Link audio,Player 1,Player 2;",
	"-;",
	"C,Cheats;",
	"H1O[6],Cheats Enabled,Yes,No;",
	"-;",
	"D0R[12],Reload Backup RAM;",
	"D0R[13],Save Backup RAM;",
	"D0O[23],Autosave,Off,On;",
	"D0-;",
	// FES: no savestate options (savestates live in DDRAM)
	"P1,Video & Audio;",
	"P1-;",
	"P1O[33:32],Aspect ratio,Original,Full Screen;", // FES: no ARC, scandoubler effects or scale; FES places the picture
	"P1-;",
	"P1O[26:24],Modify Colors,Off,GBA 2.2,GBA 1.6,NDS 1.6,VBA 1.4,75%,50%,25%;",
	"P1-;",
	"P1O[39],Sync core to video,On,Off;",
	"P1O[10:9],Flickerblend,Off,Blend,30Hz;",
	// FES: no 2XResolution (its framebuffer lives in DDRAM)
	"P1O[20],Spritelimit,Off,On;",
	"P1-;",
	"P1O[8:7],Stereo Mix,None,25%,50%,100%;",
	"P1O[19],Fast Forward Sound,On,Off;",

	"P2,Hardware;",
	"P2-;",
	"H6P2O[31:29],Solar Sensor,0%,15%,30%,42%,55%,70%,85%,100%;",
	"H2P2O[16],Turbo,Off,On;",
	"P2O[28],Homebrew BIOS(Reset!),Off,On;",

	"P3,Miscellaneous;",
	"P3-;",
	// FES: no Storage choice (always SDRAM) and no Rewind Capture (DDRAM)
	"P3O[5],Pause when OSD is open,Off,On;",
	"P3-;",
	"P3-,Only Romhacks or Crash!;",
	"P3O[40],GPIO HACK(RTC+Rumble),Off,On;",
	"P3O[42:41],Underclock CPU,0,1,2,3;",

	"- ;",
	"R0,Reset;",
	"J1,A,B,L,R,Select,Start,FastForward;", // FES: no Rewind or Savestates buttons, no savestate info strings
	// FES: a pad's A, B, X, Y are its bottom, right, left and top buttons, so each
	// GBA button is where the real one has it: B left of A. Upstream: A,B.
	"jn,B,A,L,R,Select,Start,X;",
	"V,v",`BUILD_DATE
};

wire [15:0] status_menumask = {~solar_quirk, 1'b0, cart_loaded, |cart_type, force_turbo, ~gg_active, ~bk_ena}; // FES: bit 5 was Rewind Capture
wire        forced_scandoubler;
reg  [31:0] sd_lba;
reg         sd_rd = 0;
reg         sd_wr = 0;
wire        sd_ack;
wire  [7:0] sd_buff_addr;
wire [15:0] sd_buff_dout;
wire [15:0] sd_buff_din;
wire        sd_buff_wr;
wire        img_mounted;
wire        img_readonly;
wire [63:0] img_size;
wire        ioctl_download;
wire [26:0] ioctl_addr;
wire [15:0] ioctl_dout;
wire        ioctl_wr;
wire  [7:0] ioctl_index;
reg         ioctl_wait = 0;
wire [15:0] joy_rumble;

wire [15:0] joy;
wire [15:0] joy_unmod;
wire [10:0] ps2_key;


wire [15:0] joystick_analog_0;

wire [32:0] RTC_time;

wire [63:0] status_in = cart_download ? {status[63:19],3'b000,status[15:0]} : {status[63:19],2'b00,status[16:0]}; // FES: no savestate slot

hps_io #(.CONF_STR(CONF_STR), .WIDE(1)) hps_io
(
	.clk_sys(clk_sys),
	.HPS_BUS(HPS_BUS),

	.buttons(buttons),
	.forced_scandoubler(forced_scandoubler),

	.joystick_0(joy_unmod),
	.joystick_1(joy_b), // FES: independent controls for the second console.
	.joystick_l_analog_1(analog_b),
	.joystick_0_rumble(joy_rumble),
	.ps2_key(ps2_key),

	.status(status),
	.status_in(status_in),
	.status_set(cart_download), // FES: no savestate_ui
	.status_menumask(status_menumask),

	.ioctl_addr(ioctl_addr),
	.ioctl_dout(ioctl_dout),
	.ioctl_wr(ioctl_wr),
	.ioctl_download(ioctl_download),
	.ioctl_index(ioctl_index),
	.ioctl_wait(ioctl_wait),

	.sd_lba('{sd_lba}),
	.sd_rd(sd_rd),
	.sd_wr(sd_wr),
	.sd_ack(sd_ack),
	.sd_buff_addr(sd_buff_addr),
	.sd_buff_dout(sd_buff_dout),
	.sd_buff_din('{sd_buff_din}),
	.sd_buff_wr(sd_buff_wr),

	.TIMESTAMP(RTC_time),

	.img_mounted(img_mounted),
	.img_readonly(img_readonly),
	.img_size(img_size),


   .joystick_l_analog_0(joystick_analog_0)
);

assign joy = joy_unmod; // FES: no Savestates button (bit 12)

//////////////////////////  ROM DETECT  /////////////////////////////////

always @(posedge clk_sys) begin
	code_download <= ioctl_download & &ioctl_index;
	bios_download <= ioctl_download & !ioctl_index;
	cart_download <= ioctl_download & ~&ioctl_index & |ioctl_index;
end

reg [26:0] last_addr;
reg        flash_1m;
reg  [1:0] cart_type;
reg        cart_loaded = 0;
always @(posedge clk_sys) begin
	reg [63:0] str;
	reg old_download;

	old_download <= cart_download;
	if (old_download & ~cart_download) last_addr <= ioctl_addr;

	// FES: detection now runs while the ROM streams, so its result is cleared
	// when the download starts, not when it ends.
	if (ioctl_download && ~ioctl_download_1 && ioctl_index == 1) flash_1m <= 0;
	if (~ioctl_download && ioctl_download_1 && ioctl_index == 1) begin
		cart_type <= ioctl_index[7:6];
		cart_loaded <= 1;
	end

	if(rom_wr) begin
		if({str, rom_dout[7:0]} == "FLASH1M_V") flash_1m <= 1;
		if({str[55:0], rom_dout[7:0], rom_dout[15:8]} == "FLASH1M_V") flash_1m <= 1;

		str <= {str[47:0], rom_dout[7:0], rom_dout[15:8]};
	end
end

wire force_turbo = |cart_type;

reg [11:0] bios_wraddr;
reg [31:0] bios_wrdata;
reg        bios_wr;
always @(posedge clk_sys) begin
	bios_wr <= 0;
	if(bios_download & ioctl_wr & ~status[28]) begin
		if(~ioctl_addr[1]) bios_wrdata[15:0] <= ioctl_dout;
		else begin
			bios_wrdata[31:16] <= ioctl_dout;
			bios_wraddr <= ioctl_addr[13:2];
			bios_wr <= 1;
		end
	end
end

///////////////////////////  SAVESTATE  /////////////////////////////////

// FES: no savestates or rewind until the shell offers DDRAM, where upstream
// keeps them: no savestate_ui, and gba_top never saves or loads a state.

////////////////////////////  SYSTEM  ///////////////////////////////////

wire save_eeprom, save_sram, save_flash, ss_loaded;

reg fast_forward, pause, cpu_turbo;
reg ff_latch;

always @(posedge clk_sys) begin : ffwd
	reg last_ffw;
	reg ff_was_held;
	longint ff_count;

	last_ffw <= joy[10];

	if (joy[10])
		ff_count <= ff_count + 1;

	if (~last_ffw & joy[10]) begin
		ff_latch <= 0;
		ff_count <= 0;
	end

	if ((last_ffw & ~joy[10])) begin // 100mhz clock, 0.2 seconds
		ff_was_held <= 0;

		if (ff_count < 10000000 && ~ff_was_held) begin
			ff_was_held <= 1;
			ff_latch <= 1;
		end
	end

	fast_forward <= (joy[10] | ff_latch) & ~force_turbo & ~linked; // FES: keep both clocks in step
	pause <= (force_pause & ~linked) | (status[5] & OSD_STATUS); // pause from "sync to core" or "pause in osd" (FES: no rewind capture)
	cpu_turbo <= ((status[16] & ~fast_forward) | force_turbo) & ~pause & ~linked;
end

reg [79:0] time_dout = 41'd0;
wire [79:0] time_din;
assign time_din[42 + 32 +: 80 - (42 + 32)] = '0;

wire has_rtc;
wire cart_rumble;
reg RTC_load = 0;

reg [7:0] rumble_reg = 0;

always @(posedge clk_sys) begin
	rumble_reg <= (cart_rumble ? 8'd128 : 8'd0);
end

assign joy_rumble = {8'd0, rumble_reg};

wire [15:0] GBA_AUDIO_L;
wire [15:0] GBA_AUDIO_R;

gba_top
#(
   // assume: cart may have either flash or eeprom, not both! (need to verify)
	.Softmap_GBA_FLASH_ADDR  (0),                   // 131072 (8bit)  -- 128 Kbyte Data for GBA Flash
	.Softmap_GBA_EEPROM_ADDR (0),                   //   8192 (8bit)  --   8 Kbyte Data for GBA EEProm
	.Softmap_GBA_WRam_ADDR   (131072),              //  65536 (32bit) -- 256 Kbyte Data for GBA WRam Large
	.Softmap_GBA_Gamerom_ADDR(65536+131072),        //   32MB of ROM
	.Softmap_SaveState_ADDR  (58720256),            // 65536 (64bit) -- ~512kbyte Data for SaveState (separate memory)
	.Softmap_Rewind_ADDR     (33554432),            // 65536 qwords*64 -- 64*512 Kbyte Data for Savestates
	.turbosound(1)                                  // sound buffer to play sound in turbo mode without sound pitched up (FES: an integer generic; Quartus Pro passes a Verilog value to a std_logic generic as 'X', which builds no sound output)
)
gba
(
	.clk100(clk_sys),
	.link_enable(linked), .link_child(1'b0), .link_in(cable_b), .link_out(cable_a),
	.GBA_on(run_gba),      // switching from off to on = reset (FES: held off until the ROM's last write is done)
	.GBA_lockspeed(~fast_forward),       // 1 = 100% speed, 0 = max speed
	.GBA_cputurbo(cpu_turbo),
	.GBA_flash_1m(flash_1m),          // 1 when string "FLASH1M_V" is anywhere in gamepak
	.CyclePrecalc(pause ? 16'd0 : 16'd100), // 100 seems to be ok to keep fullspeed for all games
	.Underclock(linked ? 2'b00 : status[42:41]),
   .MaxPakAddr(last_addr[26:2]),     // max byte address that will contain data, required for buggy games that read behind their own memory, e.g. zelda minish cap
	.CyclesMissing(),                 // debug only for speed measurement, keep open
	.CyclesVsyncSpeed(),              // debug only for speed measurement, keep open
	.SramFlashEnable(~sram_quirk),
	.memory_remap(memory_remap_quirk),
	.matrix_mapper(last_addr[26]),
   .increaseSSHeaderCount(1'b0),      // FES: no savestates
   .save_state(1'b0),
   .load_state(1'b0),
   .interframe_blend(linked ? 2'b00 : status[10:9]),
   .blend_addr(blend_addr), .blend_data(blend_data),
   .blend_write(blend_write), .pixel_smooth(blend_previous),
   .maxpixels(status[20] | sprite_quirk),
   .hdmode2x_bg(1'b0),               // FES: no 2x framebuffer (DDRAM)
   .hdmode2x_obj(1'b0),
   .shade_mode(shadercolors),
	.specialmodule(gpio_quirk | status[40]),
	.solar_in(status[31:29]),
	.tilt(tilt_quirk),
   .rewind_on(1'b0),                 // FES: no rewind (DDRAM)
   .rewind_active(1'b0),
   .savestate_number(0),

   .RTC_timestampNew(RTC_time[32]),
   .RTC_timestampIn(RTC_time[31:0]),
   .RTC_timestampSaved(time_dout[42 +: 32]),
   .RTC_savedtimeIn(time_dout[0 +: 42]),
   .RTC_saveLoaded(RTC_load),
   .RTC_timestampOut(time_din[42 +: 32]),
   .RTC_savedtimeOut(time_din[0 +: 42]),
   .RTC_inuse(has_rtc),

   .cheat_clear(gg_reset),
   .cheats_enabled(~status[6]),
   .cheat_on(gg_valid),
   .cheat_in(gg_code),
   .cheats_active(gg_active),

	.sdram_read_ena(sdram_req),       // triggered once for read request
	.sdram_read_done(sdram_ack),      // must be triggered once when sdram_read_data is valid after last read
	.sdram_read_addr(sdram_addr),     // all addresses are DWORD addresses!
	.sdram_read_data(sdram_dout1),    // data from last request, valid when done = 1
	.sdram_second_dword(sdram_dout2), // second dword to be read for buffering/prefetch. Must be valid 1 cycle after done = 1

	.bus_out_Din(bus_din),            // data read from WRam Large, SRAM/Flash/EEPROM
	.bus_out_Dout(bus_dout),          // data written to WRam Large, SRAM/Flash/EEPROM
	.bus_out_Adr(bus_addr),           // all addresses are DWORD addresses!
	.bus_out_rnw(bus_rd),             // read = 1, write = 0
	.bus_out_ena(bus_req),            // one cycle high for each action
	.bus_out_done(bus_ack),           // should be one cycle high when write is done or read value is valid

   // FES: the savestate memory was DDRAM; nothing saves or loads a state, and
   // a stray request is answered at once so the core never waits on it.
   .SAVE_out_Din(),
   .SAVE_out_Dout(64'd0),
   .SAVE_out_Adr(),
   .SAVE_out_rnw(),
   .SAVE_out_ena(ss_req),
   .SAVE_out_be(),
   .SAVE_out_done(ss_ack),

	.save_eeprom(save_eeprom),
	.save_sram(save_sram),
	.save_flash(save_flash),
	.load_done(ss_loaded),

	.bios_wraddr(bios_wraddr),
	.bios_wrdata(bios_wrdata),
	.bios_wr(bios_wr),

	.KeyA(joy[4]),
	.KeyB(joy[5]),
	.KeySelect(joy[8]),
	.KeyStart(joy[9]),
	.KeyRight(joy[0]),
	.KeyLeft(joy[1]),
	.KeyUp(joy[3]),
	.KeyDown(joy[2]),
	.KeyR(joy[7]),
	.KeyL(joy[6]),
	.AnalogTiltX(joystick_analog_0[7:0]),
	.AnalogTiltY(joystick_analog_0[15:8]),
	.Rumble(cart_rumble),

	.pixel_out_addr(pixel_addr),      // integer range 0 to 38399;       -- address for framebuffer
	.pixel_out_data(pixel_data),      // RGB data for framebuffer
	.pixel_out_we(pixel_we),          // new pixel for framebuffer

   // FES: no 2x framebuffer (DDRAM); hdmode2x is off, so nothing is drawn to it.
   .largeimg_out_base(),
   .largeimg_out_addr(),
   .largeimg_out_data(),
   .largeimg_out_req(),
   .largeimg_out_done(1'b0),
   .largeimg_newframe(1'b0),
   .largeimg_singlebuf(1'b0),

	.sound_out_left(GBA_AUDIO_L),
	.sound_out_right(GBA_AUDIO_R)
);

// FES: share only the immutable cartridge and the supplied boot ROM.
// In Single Pak mode a zero cartridge length selects the GBA's existing
// no-cartridge read path. P2 boots its own BIOS and runs the received
// program in private EWRAM. Neither P2 nor its save can reach the SD slot.
gba_top #(
	.Softmap_GBA_FLASH_ADDR(CHILD_BASE),
	.Softmap_GBA_EEPROM_ADDR(CHILD_BASE),
	.Softmap_GBA_WRam_ADDR(CHILD_BASE + 131072),
	.Softmap_GBA_Gamerom_ADDR(65536+131072),
	.Softmap_SaveState_ADDR(58720256),
	.Softmap_Rewind_ADDR(33554432),
	.turbosound(0)
) gba_b (
	.clk100(clk_sys),
	.link_enable(linked), .link_child(1'b1), .link_in(cable_a), .link_out(cable_b),
	.GBA_on(run_gba && linked),
	.GBA_lockspeed(1'b1), .GBA_cputurbo(1'b0), .Underclock(2'd0),
	.CyclePrecalc(pause ? 16'd0 : 16'd100),
	.MaxPakAddr(twin ? last_addr[26:2] : 25'd0),
	.GBA_flash_1m(twin && flash_1m), .SramFlashEnable(twin && !sram_quirk),
	.memory_remap(twin && memory_remap_quirk), .matrix_mapper(1'b0),
	.increaseSSHeaderCount(1'b0), .save_state(1'b0), .load_state(1'b0),
	.blend_addr(), .blend_data(), .blend_write(), .pixel_smooth(15'd0),
	.interframe_blend(2'd0), .maxpixels(status[20] || (twin && sprite_quirk)),
	.hdmode2x_bg(1'b0), .hdmode2x_obj(1'b0), .shade_mode(shadercolors),
	.specialmodule(twin && (gpio_quirk || status[40])),
	.solar_in(status[31:29]), .tilt(twin && tilt_quirk),
	.rewind_on(1'b0), .rewind_active(1'b0), .savestate_number(0),
	.RTC_timestampNew(RTC_time[32]), .RTC_timestampIn(RTC_time[31:0]),
	.RTC_timestampSaved(32'd0), .RTC_savedtimeIn(42'd0), .RTC_saveLoaded(1'b0),
	.cheat_clear(1'b0), .cheats_enabled(1'b0), .cheat_on(1'b0), .cheat_in(128'd0),
	.sdram_read_ena(cart_req_b), .sdram_read_done(cart_ack_b),
	.sdram_read_addr(cart_addr_b), .sdram_read_data(sdram_dout1),
	.sdram_second_dword(sdram_dout2),
	.bus_out_Din(work_data_b), .bus_out_Dout(bus_dout), .bus_out_Adr(work_addr_b),
	.bus_out_rnw(work_read_b), .bus_out_ena(work_req_b), .bus_out_done(work_ack_b),
	.SAVE_out_Dout(64'd0), .SAVE_out_ena(ss_req_b), .SAVE_out_done(ss_ack_b),
	.bios_wraddr(bios_wraddr), .bios_wrdata(bios_wrdata), .bios_wr(bios_wr),
	.KeyA(joy_b[4]), .KeyB(joy_b[5]), .KeySelect(joy_b[8]), .KeyStart(joy_b[9]),
	.KeyRight(joy_b[0]), .KeyLeft(joy_b[1]), .KeyUp(joy_b[3]), .KeyDown(joy_b[2]),
	.KeyR(joy_b[7]), .KeyL(joy_b[6]),
	.AnalogTiltX(analog_b[7:0]), .AnalogTiltY(analog_b[15:8]),
	.pixel_out_addr(pixel_addr_b), .pixel_out_data(pixel_data_b), .pixel_out_we(pixel_we_b),
	.largeimg_out_done(1'b0), .largeimg_newframe(1'b0), .largeimg_singlebuf(1'b0),
	.sound_out_left(audio_bl), .sound_out_right(audio_br)
);

wire hear_b = linked && status[45];
assign AUDIO_L = hear_b ? audio_bl : (fast_forward && status[19]) ? 16'd0 : GBA_AUDIO_L;
assign AUDIO_R = hear_b ? audio_br : (fast_forward && status[19]) ? 16'd0 : GBA_AUDIO_R;

////////////////////////////  QUIRKS  //////////////////////////////////

always @(posedge clk_sys) begin
	reg [31:0] cart_id;

	// FES: cleared as the download starts; the ROM's words are scanned while it streams.
	if (ioctl_download && ~ioctl_download_1 && ioctl_index == 1) begin
      sram_quirk         <= 0;
      memory_remap_quirk <= 0;
      gpio_quirk         <= 0;
      tilt_quirk         <= 0;
      solar_quirk        <= 0;
      sprite_quirk       <= 0;
   end

	if(rom_wr) begin
		if(rom_addr[26:4] == 'hA) begin
			if(rom_addr[3:0] >= 12) cart_id[{4'd14 - rom_addr[3:0], 3'd0} +:16] <= {rom_dout[7:0],rom_dout[15:8]};
		end
		if(rom_addr == 'hB0) begin
			if(cart_id[31:8] == "AR8" ) begin sram_quirk <= 1;                                             end // Rocky US
			if(cart_id[31:8] == "ARO" ) begin sram_quirk <= 1;                                             end // Rocky EU
			if(cart_id[31:8] == "ALG" ) begin sram_quirk <= 1;                                             end // Dragon Ball Z - The Legacy of Goku
			if(cart_id[31:8] == "ALF" ) begin sram_quirk <= 1;                                             end // Dragon Ball Z - The Legacy of Goku II
			if(cart_id[31:8] == "BLF" ) begin sram_quirk <= 1;                                             end // 2 Games in 1 - Dragon Ball Z - The Legacy of Goku I & II
			if(cart_id[31:8] == "BDB" ) begin sram_quirk <= 1;                                             end // Dragon Ball Z - Taiketsu
			if(cart_id[31:8] == "BG3" ) begin sram_quirk <= 1;                                             end // Dragon Ball Z - Buu's Fury
			if(cart_id[31:8] == "BDV" ) begin sram_quirk <= 1;                                             end // Dragon Ball Z - Advanced Adventure
			if(cart_id[31:8] == "A2Y" ) begin sram_quirk <= 1;                                             end // Top Gun - Combat Zones
			if(cart_id[31:8] == "AI2" ) begin sram_quirk <= 1;                                             end // Iridion II
			if(cart_id[31:8] == "BT4" ) begin sram_quirk <= 1;                                             end // Dragon Ball GT Transformation			
			if(cart_id[31:8] == "BPE" ) begin gpio_quirk <= 1;                                             end // POKEMON Emerald
			if(cart_id[31:8] == "AXV" ) begin gpio_quirk <= 1;                                             end // POKEMON Ruby
			if(cart_id[31:8] == "AXP" ) begin gpio_quirk <= 1;                                             end // POKEMON Sapphire
			if(cart_id[31:8] == "RZW" ) begin gpio_quirk <= 1;                                             end // WarioWare Twisted
			if(cart_id[31:8] == "BKA" ) begin gpio_quirk <= 1;                                             end // Sennen Kazoku
			if(cart_id[31:8] == "BR4" ) begin gpio_quirk <= 1;                                             end // Rockman EXE 4.5
			if(cart_id[31:8] == "V49" ) begin gpio_quirk <= 1;                                             end // Drill Dozer
			if(cart_id[31:8] == "2GB" ) begin gpio_quirk <= 1;                                             end // Goodboy Galaxy
			if(cart_id[31:8] == "BHG" ) begin                                           sprite_quirk <= 1; end // Gunstar Super Heroes
			if(cart_id[31:8] == "BGX" ) begin                                           sprite_quirk <= 1; end // Gunstar Super Heroes
			if(cart_id[31:8] == "KHP" ) begin tilt_quirk <= 1;                                             end // Koro Koro Puzzle JP
			if(cart_id[31:8] == "KYG" ) begin tilt_quirk <= 1;                                             end // Yoshi's Topsy-Turvy
			if(cart_id[31:8] == "U3I" ) begin gpio_quirk <= 1; solar_quirk <= 1;                           end // Boktai 1
			if(cart_id[31:8] == "U32" ) begin gpio_quirk <= 1; solar_quirk <= 1;                           end // Boktai 2
			if(cart_id[31:8] == "U33" ) begin gpio_quirk <= 1; solar_quirk <= 1;                           end // Boktai 3
			if(cart_id       == "FBME") begin sram_quirk <= 1; memory_remap_quirk <= 1;                    end // Classic NES Series Bomberman
			if(cart_id       == "FADE") begin sram_quirk <= 1; memory_remap_quirk <= 1;                    end // Classic NES Series Castlevania
			if(cart_id       == "FDKE") begin sram_quirk <= 1; memory_remap_quirk <= 1;                    end // Classic NES Series Donkey Kong
			if(cart_id       == "FDME") begin sram_quirk <= 1; memory_remap_quirk <= 1;                    end // Classic NES Series DR. MARIO
			if(cart_id       == "FEBE") begin sram_quirk <= 1; memory_remap_quirk <= 1;                    end // Classic NES Series EXCITEBIKE
			if(cart_id       == "FICE") begin sram_quirk <= 1; memory_remap_quirk <= 1;                    end // Classic NES Series ICE CLIMBER
			if(cart_id       == "FMRE") begin sram_quirk <= 1; memory_remap_quirk <= 1;                    end // Classic NES Series NES METROID
			if(cart_id       == "FP7E") begin sram_quirk <= 1; memory_remap_quirk <= 1;                    end // Classic NES Series PAC-MAN
			if(cart_id       == "FSME") begin sram_quirk <= 1; memory_remap_quirk <= 1;                    end // Classic NES Series SUPER MARIO Bros
			if(cart_id       == "FZLE") begin sram_quirk <= 1; memory_remap_quirk <= 1;                    end // Classic NES Series The Legend of Zelda
			if(cart_id       == "FXVE") begin sram_quirk <= 1; memory_remap_quirk <= 1;                    end // Classic NES Series XEVIOUS
			if(cart_id       == "FLBE") begin sram_quirk <= 1; memory_remap_quirk <= 1;                    end // Classic NES Series Zelda II - The Adventure of Link
			if(cart_id       == "FSRJ") begin sram_quirk <= 1; memory_remap_quirk <= 1;                    end // Famicom Mini - Dai-2-ji Super Robot Taisen (Japan) (Promo)
			if(cart_id       == "FGZJ") begin sram_quirk <= 1; memory_remap_quirk <= 1;                    end // Famicom Mini - Kidou Senshi Z Gundam - Hot Scramble (Japan) (Promo)
			if(cart_id       == "FSDJ") begin sram_quirk <= 1; memory_remap_quirk <= 1; sprite_quirk <= 1; end // Famicom Mini 30 - SD Gundam World - Gachapon Senshi Scramble Wars
			if(cart_id       == "FADJ") begin sram_quirk <= 1; memory_remap_quirk <= 1; sprite_quirk <= 1; end // Famicom Mini 29 - Akumajou Dracula
			if(cart_id       == "FTUJ") begin sram_quirk <= 1;                          sprite_quirk <= 1; end // Famicom Mini 28 - Famicom Tantei Club Part II - Ushiro ni Tatsu Shoujo - Zen, Kouhen
			if(cart_id       == "FTKJ") begin sram_quirk <= 1;                          sprite_quirk <= 1; end // Famicom Mini 27 - Famicom Tantei Club - Kieta Koukeisha - Zen, Kouhen
			if(cart_id       == "FFMJ") begin sram_quirk <= 1;                          sprite_quirk <= 1; end // Famicom Mini 26 - Famicom Mukashibanashi - Shin Onigashima - Zen, Kouhen
			if(cart_id       == "FLBJ") begin sram_quirk <= 1;                          sprite_quirk <= 1; end // Famicom Mini 25 - The Legend of Zelda 2 - Link no Bouken
			if(cart_id       == "FPTJ") begin sram_quirk <= 1;                          sprite_quirk <= 1; end // Famicom Mini 24 - Hikari Shinwa - Palthena no Kagami
			if(cart_id       == "FMRJ") begin sram_quirk <= 1;                          sprite_quirk <= 1; end // Famicom Mini 23 - Metroid
			if(cart_id       == "FNMJ") begin sram_quirk <= 1;                          sprite_quirk <= 1; end // Famicom Mini 22 - Nazo no Murasame Jou
			if(cart_id       == "FM2J") begin sram_quirk <= 1; memory_remap_quirk <= 1; sprite_quirk <= 1; end // Famicom Mini 21 - Super Mario Bros. 2
			if(cart_id       == "FGGJ") begin sram_quirk <= 1; memory_remap_quirk <= 1;                    end // Famicom Mini 20 - Ganbare Goemon! - Karakuri Douchuu
			if(cart_id       == "FTWJ") begin sram_quirk <= 1; memory_remap_quirk <= 1;                    end // Famicom Mini 19 - Twin Bee
			if(cart_id       == "FMKJ") begin sram_quirk <= 1; memory_remap_quirk <= 1;                    end // Famicom Mini 18 - Makaimura
			if(cart_id       == "FTBJ") begin sram_quirk <= 1; memory_remap_quirk <= 1;                    end // Famicom Mini 17 - Takahashi Meijin no Bouken-jima
			if(cart_id       == "FDDJ") begin sram_quirk <= 1; memory_remap_quirk <= 1;                    end // Famicom Mini 16 - Dig Dug
			if(cart_id       == "FDMJ") begin sram_quirk <= 1; memory_remap_quirk <= 1;                    end // Famicom Mini 15 - Dr. Mario
			if(cart_id       == "FWCJ") begin sram_quirk <= 1; memory_remap_quirk <= 1;                    end // Famicom Mini 14 - Wrecking Crew
			if(cart_id       == "FVFJ") begin sram_quirk <= 1; memory_remap_quirk <= 1;                    end // Famicom Mini 13 - Balloon Fight
			if(cart_id       == "FCLJ") begin sram_quirk <= 1; memory_remap_quirk <= 1;                    end // Famicom Mini 12 - Clu Clu Land
			if(cart_id       == "FMBJ") begin sram_quirk <= 1; memory_remap_quirk <= 1;                    end // Famicom Mini 11 - Mario Bros.
			if(cart_id       == "FSOJ") begin sram_quirk <= 1; memory_remap_quirk <= 1;                    end // Famicom Mini 10 - Star Soldier
			if(cart_id       == "FBMJ") begin sram_quirk <= 1; memory_remap_quirk <= 1;                    end // Famicom Mini 09 - Bomber Man
			if(cart_id       == "FMPJ") begin sram_quirk <= 1; memory_remap_quirk <= 1;                    end // Famicom Mini 08 - Mappy
			if(cart_id       == "FXVJ") begin sram_quirk <= 1; memory_remap_quirk <= 1;                    end // Famicom Mini 07 - Xevious
			if(cart_id       == "FPMJ") begin sram_quirk <= 1; memory_remap_quirk <= 1;                    end // Famicom Mini 06 - Pac-Man
			if(cart_id       == "FZLJ") begin sram_quirk <= 1; memory_remap_quirk <= 1;                    end // Famicom Mini 05 - Zelda no Densetsu 1 - The Hyrule Fantasy
			if(cart_id       == "FEBJ") begin sram_quirk <= 1; memory_remap_quirk <= 1;                    end // Famicom Mini 04 - Excitebike
			if(cart_id       == "FICJ") begin sram_quirk <= 1; memory_remap_quirk <= 1;                    end // Famicom Mini 03 - Ice Climber
			if(cart_id       == "FDKJ") begin sram_quirk <= 1; memory_remap_quirk <= 1;                    end // Famicom Mini 02 - Donkey Kong
			if(cart_id       == "FSMJ") begin sram_quirk <= 1; memory_remap_quirk <= 1;                    end // Famicom Mini 01 - Super Mario Bros.
		end
	end
end

////////////////////////////  MEMORY  ///////////////////////////////////

localparam ROM_START = (65536+131072)*4;

// FES: always SDRAM. Upstream falls back to DDRAM for a missing SDRAM module
// or a 64 MiB cartridge; the DE25's SDRAM chip holds any other GBA cartridge
// above the work RAM, and the shell offers no DDRAM yet.

assign sdram_dout1 = sdr_sdram_dout1; // FES: declared at the top
assign sdram_dout2 = sdr_sdram_dout2; // FES: declared at the top

assign bus_dout = sdr_bus_dout; // FES: declared at the top


// FES: the ROM download. Upstream has Main_MiSTer write the file into DDRAM
// (CONF_STR "Load,300C0000") and then copies it into SDRAM. FES sends the file
// through ioctl, so each pair of 16-bit words goes straight into SDRAM through
// channel 2 (as upstream's copy did), with ioctl_wait held until the write is
// done. rom_wr, rom_addr and rom_dout carry the words to the FLASH1M_V and
// quirk detection, as upstream's copy rebuilt them.
reg [26:0] romwr_addr;
reg [31:0] romwr_data;
reg        romwr_req = 0;
reg        romwr_half = 0;
reg        cart_download_1 = 0;

always @(posedge clk_sys) begin
	romwr_req <= 0;
	rom_wr    <= 0;
	cart_download_1 <= cart_download;

	if(cart_download & ioctl_wr) begin
		rom_wr   <= 1;
		rom_addr <= ioctl_addr;
		rom_dout <= ioctl_dout;
		if(~ioctl_addr[1]) begin
			romwr_data[15:0] <= ioctl_dout;
			romwr_half <= 1;
		end
		else begin
			romwr_data[31:16] <= ioctl_dout;
			romwr_addr <= {ioctl_addr[26:2], 2'b00} + ROM_START[26:0];
			romwr_half <= 0;
			romwr_req  <= 1;
			romwr_busy <= 1;
			ioctl_wait <= 1;
		end
	end

	// A file whose size is not a multiple of four ends on a low half, at the
	// address of this download's last write (rom_addr; last_addr is updated
	// on this same edge, so here it still holds the previous cartridge's).
	if(cart_download_1 & ~cart_download & romwr_half) begin
		romwr_data[31:16] <= 16'd0;
		romwr_addr <= {rom_addr[26:2], 2'b00} + ROM_START[26:0];
		romwr_half <= 0;
		romwr_req  <= 1;
		romwr_busy <= 1;
	end

	if(sdr_bus_ack) begin
		ioctl_wait <= 0;
		romwr_busy <= 0;
	end
	if(~cart_download & ~cart_download_1) ioctl_wait <= 0;
end

// FES: the existing single-GBA path has no extra arbitration cycle.
wire cart_req, cart_ack_a;
wire [24:0] cart_addr;
fes_link_mux #(.WIDTH(25)) rom_mux (
	.clk(clk_sys), .reset(!linked || !run_gba),
	.req_a(sdram_req), .req_b(cart_req_b),
	.payload_a(sdram_addr), .payload_b(cart_addr_b),
	.ready_a(cart_ack_a), .ready_b(cart_ack_b),
	.request(cart_req), .payload(cart_addr), .ready(sdr_sdram_ack)
);
assign sdram_ack = linked ? cart_ack_a : sdr_sdram_ack;

wire work_req, work_ack_a, work_read;
wire [23:0] work_addr;
wire [31:0] work_data;
fes_link_mux #(.WIDTH(57)) work_mux (
	.clk(clk_sys), .reset(!linked || !run_gba),
	.req_a(bus_req), .req_b(work_req_b),
	.payload_a({bus_rd,bus_addr,bus_din}), .payload_b({work_read_b,work_addr_b,work_data_b}),
	.ready_a(work_ack_a), .ready_b(work_ack_b),
	.request(work_req), .payload({work_read,work_addr,work_data}), .ready(sdr_bus_ack)
);
assign bus_ack = linked ? work_ack_a : sdr_bus_ack;

// P2's 128 KiB backup occupies a separate 512 KiB (one byte per word).
// Blank it on every twin launch. Never reuse data left by another game.
reg [16:0] clear_word = 0;
reg clear_pending = 0;
wire clear_req = clear_child && !clear_pending && !cart_download && !cart_download_1 && !romwr_busy;
wire [23:0] clear_addr = CHILD_BASE + clear_word;
always @(posedge clk_sys) begin
	if (cart_download) begin
		clear_word <= 0;
		clear_pending <= 0;
		clear_child <= status[44:43] == LINK_TWIN;
	end else if (clear_req) begin
		clear_pending <= 1;
	end else if (clear_pending && sdr_bus_ack) begin
		clear_pending <= 0;
		clear_word <= clear_word + 1'd1;
		if (&clear_word) clear_child <= 0;
	end
end

sdram sdram
(
	.*,
	.linked(linked),
	.init(~pll_locked),
	.clk(clk_sys),
	.clk_capture(clk_sdram_read), // FES

	.ch1_addr({linked ? cart_addr : sdram_addr, 1'b0}),
	.ch1_din(16'b0),
	.ch1_dout({sdr_sdram_dout2, sdr_sdram_dout1}),
	.ch1_req(linked ? cart_req : sdram_req),
	.ch1_rnw(1'b1), // FES: channel 1 only reads (the ROM)
	.ch1_ready(sdr_sdram_ack),

	.ch2_addr(romwr_busy ? romwr_addr[26:1] : {1'b0, clear_child ? clear_addr : linked ? work_addr : bus_addr, 1'b0}),
	.ch2_din(romwr_busy ? romwr_data : clear_child ? 32'hFFFFFFFF : linked ? work_data : bus_din),
	.ch2_dout(sdr_bus_dout),
	.ch2_req(romwr_req | clear_req | (run_gba & (linked ? work_req : bus_req))),
	.ch2_rnw(romwr_busy || clear_child ? 1'b0 : linked ? work_read : bus_rd),
	.ch2_ready(sdr_bus_ack),

	.ch3_addr({sd_lba[7:0],bram_addr}),
	.ch3_din(bram_dout),
	.ch3_dout(sdr_bram_din),
	.ch3_req(bram_req),
	.ch3_rnw(~bk_loading || extra_data_addr),
	.ch3_ready(sdr_bram_ack)
);

// FES: no DDRAM: no ddram controller, savestate channel, framebuffer, its
// gamma curves or the ROM copy from DDRAM. A savestate request (none is made)
// is acknowledged the next clock.
always @(posedge clk_sys) ss_ack <= ss_req;

assign {DDRAM_CLK, DDRAM_BURSTCNT, DDRAM_ADDR, DDRAM_DIN, DDRAM_BE, DDRAM_RD, DDRAM_WE} = '0;

/////////////////

wire [127:0] time_din_h = {32'd0, time_din, "RT"};
wire [15:0] bram_din = sdr_bram_din; // FES: always SDRAM
wire        bram_ack = sdr_bram_ack;
assign sd_buff_din = extra_data_addr ? (time_din_h[{sd_buff_addr[2:0], 4'b0000} +: 16]) : bram_buff_out;

altsyncram	altsyncram_component
(
	.address_a (bram_addr),
	.address_b (sd_buff_addr),
	.clock0 (clk_sys), // FES: no clock1 (port b registers on clock0; Quartus Pro refuses a connected unused clock1)
	.data_a (bram_din),
	.data_b (sd_buff_dout),
	.wren_a (~bk_loading & bram_ack),
	.wren_b (sd_buff_wr && ~extra_data_addr),
	.q_a (bram_dout),
	.q_b (bram_buff_out),
	.byteena_a (1'b1),
	.byteena_b (1'b1),
	.clocken0 (1'b1),
	.rden_a (1'b1),
	.rden_b (1'b1)
);
defparam
	altsyncram_component.address_reg_b = "CLOCK0", // FES: Agilex 5 has no two-clock true dual port; both clocks were clk_sys
	altsyncram_component.clock_enable_input_a = "BYPASS",
	altsyncram_component.clock_enable_input_b = "BYPASS",
	altsyncram_component.clock_enable_output_a = "BYPASS",
	altsyncram_component.clock_enable_output_b = "BYPASS",
	altsyncram_component.indata_reg_b = "CLOCK0",
	altsyncram_component.intended_device_family = "Cyclone V",
	altsyncram_component.lpm_type = "altsyncram",
	altsyncram_component.numwords_a = 256,
	altsyncram_component.numwords_b = 256,
	altsyncram_component.operation_mode = "BIDIR_DUAL_PORT",
	altsyncram_component.outdata_aclr_a = "NONE",
	altsyncram_component.outdata_aclr_b = "NONE",
	altsyncram_component.outdata_reg_a = "UNREGISTERED",
	altsyncram_component.outdata_reg_b = "UNREGISTERED",
	altsyncram_component.power_up_uninitialized = "FALSE",
	altsyncram_component.read_during_write_mode_port_a = "NEW_DATA_WITH_NBE_READ", // FES: Agilex 5 has no NO_NBE read; there are no byte enables
	altsyncram_component.read_during_write_mode_port_b = "NEW_DATA_WITH_NBE_READ",
	altsyncram_component.widthad_a = 8,
	altsyncram_component.widthad_b = 8,
	altsyncram_component.width_a = 16,
	altsyncram_component.width_b = 16,
	altsyncram_component.width_byteena_a = 1,
	altsyncram_component.width_byteena_b = 1,
	altsyncram_component.wrcontrol_wraddress_reg_b = "CLOCK0";

reg bram_tx_start;
reg bram_tx_finish;

always @(posedge clk_sys) begin
	reg state;

	bram_req <= 0;

	if (sd_lba[8] || (extra_data_addr && bram_tx_start)) begin
		if (~&bram_addr)
			bram_tx_finish <= 1;
	end else if(~bram_tx_start) {bram_addr, state, bram_tx_finish} <= 0;
	else if(~bram_tx_finish) begin
		if(!state) begin
			bram_req <= 1;
			state <= 1;
		end
		else if(bram_ack) begin
			state <= 0;
			if(~&bram_addr) bram_addr <= bram_addr + 1'd1;
			else bram_tx_finish <= 1;
		end
	end
end

////////////////////////////  VIDEO  ////////////////////////////////////


reg vsync;
always @(posedge clk_sys) begin
	reg [7:0] sync;

	sync <= sync << 1;
	if(pixel_we && pixel_addr == 0) sync <= 1;

	vsync <= |sync;
end

reg [17:0] vram[38400];
always @(posedge clk_sys) if(pixel_we) vram[pixel_addr] <= pixel_data;
// FES: P2's display and solo P1's flicker blend have disjoint lifetimes.
wire [17:0] rgb_b;
wire [15:0] pair_addr;
wire [17:0] pair_rgb;
wire pair_hs, pair_vs, pair_de, pair_ce;
always @(posedge CLK_VIDEO) rgb <= vram[linked ? pair_addr : px_addr];
fes_link_frame frame (
	.clock(clk_sys), .reset(reset), .linked(linked),
	.blend_addr(blend_addr), .blend_data(blend_data),
	.blend_write(blend_write), .previous(blend_previous),
	.child_addr(pixel_addr_b), .child_data(pixel_data_b),
	.child_write(pixel_we_b), .display_addr(pair_addr), .pixel(rgb_b)
);
fes_link_video panels (
	.clock(CLK_VIDEO), .enable(linked), .address(pair_addr),
	.pixel_a(rgb), .pixel_b(rgb_b), .rgb(pair_rgb),
	.hs(pair_hs), .vs(pair_vs), .de(pair_de), .ce(pair_ce)
);

wire sync_core = ~status[39];

reg hs, vs, hbl, vbl, ce_pix;
reg [5:0] r,g,b;
reg [13:0] force_pause_cnt;

always @(posedge CLK_VIDEO) begin
	localparam V_START = 62;

	reg [8:0] x,y;
	reg [2:0] div;
	reg old_vsync;

	div <= div + 1'd1;

	ce_pix <= 0;
	if(!div) begin
		ce_pix <= 1;

		{r,g,b} <= rgb;

		if(x == 240) hbl <= 1;
		if(x == 000) hbl <= 0;

		if(x == 293) begin
			hs <= 1;

			if(y == 1)   vs <= 1;
			if(y == 4)   vs <= 0;
		end

		if(x == 293+32)    hs  <= 0;

		if(y == V_START)     vbl <= 0;
		if(y >= V_START+160) vbl <= 1;
	end

	if(ce_pix) begin
		if(vbl) px_addr <= 0;
		else if(!hbl) px_addr <= px_addr + 1'd1;

		x <= x + 1'd1;
		if(x == 398) begin
			x <= 0;
			if (~&y) y <= y + 1'd1;
			if (sync_core && y >= 263) y <= 0;

			if (y == V_START-1) begin
				// Pause the core for 22 Gameboy lines to avoid reading & writing overlap (tearing)
				force_pause <= (sync_core && ~fast_forward && pixel_addr < (240*22));
				force_pause_cnt <= 14'd10164; // 22* 264/228 *399
			end
		end

		if (force_pause) begin
			if (force_pause_cnt > 0)
				force_pause_cnt <= force_pause_cnt - 1'b1;
			else
				force_pause <= 0;
		end

	end

	old_vsync <= vsync;
	if(~old_vsync & vsync) begin
		if(~sync_core & vbl) begin
			x <= 0;
			y <= 0;
			vs <= 0;
			hs <= 0;
		end
	end

	// Avoid lost sync by reset, but force clearing reset at initial core load
	if (x == 0 && (y == 0 || y == 511))
		hold_reset <= 1'b0;
	else if (reset & sync_core)
		hold_reset <= 1'b1;

end

assign VGA_F1 = 0;
assign VGA_SL = 2'd0; // FES: no scanline effect (FES draws its own)

wire [17:0] display_rgb = linked ? pair_rgb : {r,g,b};
wire [7:0] r_in = {display_rgb[17:12],display_rgb[17:16]};
wire [7:0] g_in = {display_rgb[11:6],display_rgb[11:10]};
wire [7:0] b_in = {display_rgb[5:0],display_rgb[5:4]};

//wire [7:0] luma = r_in[7:3] + g_in[7:1] + g_in[7:2] + b_in[7:3];
wire [7:0] luma = r_in[7:2] + g_in[7:1] + g_in[7:3] + b_in[7:3];

logic [7:0] r_out, g_out, b_out; // FES: variables (assigned in always_comb)
always_comb begin
	case(desatcolors)
		0: begin
				r_out = r_in;
				g_out = g_in;
				b_out = b_in;
			end
		1: begin
				r_out = r_in[7:1] + r_in[7:2] + luma[7:2];
				g_out = g_in[7:1] + g_in[7:2] + luma[7:2];
				b_out = b_in[7:1] + b_in[7:2] + luma[7:2];
			end
		2: begin
				r_out = r_in[7:1] + luma[7:1];
				g_out = g_in[7:1] + luma[7:1];
				b_out = b_in[7:1] + luma[7:1];
			end
      3: begin
				r_out = luma[7:1] + luma[7:2] + r_in[7:2];
				g_out = luma[7:1] + luma[7:2] + g_in[7:2];
				b_out = luma[7:1] + luma[7:2] + b_in[7:2];
			end
	endcase
end

always @(posedge clk_sys) begin
	if(status[26:24] < 5) begin
      shadercolors = status[26:24];
      desatcolors  = 0;
   end
   else begin
      shadercolors = 0;
      desatcolors  = status[25:24];
   end
end

// FES: FES scales and places the picture itself, so the core gives the shell
// its native 240x160 picture, registered on its pixel enable, and its aspect
// ratio, in place of video_mixer (scandoubler, hq2x, gamma) and video_freak
// (scale). Full screen is a zero ratio, as upstream's. ce_pix is a one-clock
// pulse on CLK_VIDEO, so CE_PIXEL follows it a clock later with the word it
// marks.
reg        vid_ce;
reg  [7:0] vid_r, vid_g, vid_b;
reg        vid_hs, vid_vs, vid_de;
always @(posedge CLK_VIDEO) begin
	vid_ce <= linked ? pair_ce : ce_pix;
	if (linked ? pair_ce : ce_pix) begin
		{vid_r, vid_g, vid_b} <= {r_out, g_out, b_out};
		{vid_hs, vid_vs} <= linked ? {pair_hs, pair_vs} : {hs, vs};
		vid_de <= linked ? pair_de : ~(hbl | vbl);
	end
end
assign CE_PIXEL = vid_ce;
assign {VGA_R, VGA_G, VGA_B} = {vid_r, vid_g, vid_b};
assign {VGA_HS, VGA_VS, VGA_DE} = {vid_hs, vid_vs, vid_de};

wire [1:0] ar = status[33:32];
reg [12:0] arx, ary;
always @(posedge CLK_VIDEO) begin
	arx <= linked ? 13'd16 : ar[0] ? 13'd0 : 13'd3;
	ary <= linked ? 13'd9 : ar[0] ? 13'd0 : 13'd2;
end
assign VIDEO_ARX = arx;
assign VIDEO_ARY = ary;


/////////////////////////  STATE SAVE/LOAD  /////////////////////////////
wire bk_load     = status[12];
wire bk_save     = status[13];
wire bk_autosave = status[23];
wire bk_write    = (save_eeprom|save_sram|save_flash) && bus_req;

reg  bk_ena      = 0;

reg bk_record_rtc = 0;

assign extra_data_addr = sd_lba[8:0] > save_sz; // FES: declared at the top

always @(posedge clk_sys) begin
	if (bk_write)      bk_pending <= 1;
	else if (bk_state) bk_pending <= 0;
end
reg use_img;

always @(posedge clk_sys) begin : size_block
	reg old_downloading;

	old_downloading <= cart_download;
	if(~old_downloading & cart_download) {use_img, save_sz} <= 0;

	if(bus_req & ~use_img) begin
		if(save_eeprom) save_sz <= save_sz | 8'hF;
		if(save_sram)   save_sz <= save_sz | 8'h3F;
		if(save_flash)  save_sz <= save_sz | {flash_1m, 7'h7F};
	end

	if(img_mounted && img_size && !img_readonly) begin
		use_img <= 1;
		if (!(img_size[17:9] & (img_size[17:9] - 9'd1))) // Power of two
			save_sz <= img_size[17:9] - 1'd1;
		else                                             // Assume one extra sector of RTC data
			save_sz <= img_size[17:9] - 2'd2;
	end

	bk_ena <= |save_sz;
end

wire bk_save_a = OSD_STATUS & bk_autosave;

// FES: at module scope, where Quartus Pro keeps their initial values (Warning 16754).
reg old_load = 0, old_save = 0, old_save_a = 0, old_ack;
always @(posedge clk_sys) begin
	reg [1:0] state;

	old_load   <= bk_load;
	old_save   <= bk_save;
	old_save_a <= bk_save_a;
	old_ack    <= sd_ack;

	if(~old_ack & sd_ack) {sd_rd, sd_wr} <= 0;

	if(!bk_state) begin
		bram_tx_start <= 0;
		state <= 0;
		sd_lba <= 0;
		time_dout <= {5'd0, RTC_time, 42'd0};
		bk_loading <= 0;
		if(bk_ena & ((~old_load & bk_load) | (~old_save & bk_save) | (~old_save_a & bk_save_a & bk_pending) | (cart_download & img_mounted))) begin
			bk_state <= 1;
			bk_loading <= bk_load | img_mounted;
		end
	end
	else if(bk_loading) begin
		case(state)
			0: begin
					sd_rd <= 1;
					state <= 1;
				end
			1: if(old_ack & ~sd_ack) begin
					bram_tx_start <= 1;
					state <= 2;
				end
			2: if(bram_tx_finish) begin
					bram_tx_start <= 0;
					state <= 0;
					sd_lba <= sd_lba + 1'd1;

					// always read max possible size
					if(sd_lba[8:0] == 9'h100) begin
						bk_record_rtc <= 0;
						bk_state <= 0;
						RTC_load <= 0;
					end
				end
		endcase

		if (extra_data_addr) begin
			if (~|sd_buff_addr && sd_buff_wr && sd_buff_dout == "RT") begin
				bk_record_rtc <= 1;
				RTC_load <= 0;
			end
		end

		if (bk_record_rtc) begin
			if (sd_buff_addr < 6 && sd_buff_addr >= 1)
				time_dout[{sd_buff_addr[2:0] - 3'd1, 4'b0000} +: 16] <= sd_buff_dout;

			if (sd_buff_addr > 5)
				RTC_load <= 1;

			if (&sd_buff_addr)
				bk_record_rtc <= 0;
		end
	end
	else begin
		case(state)
			0: begin
					bram_tx_start <= 1;
					state <= 1;
				end
			1: if(bram_tx_finish) begin
					bram_tx_start <= 0;
					sd_wr <= 1;
					state <= 2;
				end
			2: if(old_ack & ~sd_ack) begin
					state <= 0;
					sd_lba <= sd_lba + 1'd1;

					if (sd_lba[8:0] == {1'b0, save_sz} + (has_rtc ? 9'd1 : 9'd0))
						bk_state <= 0;
				end
		endcase
	end
end

////////////////////////////  CODES  ///////////////////////////////////

// Code layout:
// {code flags,     32'b address, 32'b compare, 32'b replace}
//  127:96          95:64         63:32         31:0
// Integer values are in BIG endian byte order, so it up to the loader
// or generator of the code to re-arrange them correctly.
always_ff @(posedge clk_sys) begin

   gg_reset <= 0;
   ioctl_download_1 <= ioctl_download;
	if (ioctl_download && ~ioctl_download_1 && ioctl_index == 255) begin
      gg_reset <= 1;
   end

   gg_valid <= 0;
	if (code_download & ioctl_wr) begin
		case (ioctl_addr[3:0])
			0:  gg_code[111:96]  <= ioctl_dout; // Flags Bottom Word
			2:  gg_code[127:112] <= ioctl_dout; // Flags Top Word
			4:  gg_code[79:64]   <= ioctl_dout; // Address Bottom Word
			6:  gg_code[95:80]   <= ioctl_dout; // Address Top Word
			8:  gg_code[47:32]   <= ioctl_dout; // Compare Bottom Word
			10: gg_code[63:48]   <= ioctl_dout; // Compare top Word
			12: gg_code[15:0]    <= ioctl_dout; // Replace Bottom Word
			14: begin
				gg_code[31:16]    <= ioctl_dout; // Replace Top Word
				gg_valid          <= 1;          // Clock it in
			end
		endcase
	end
end

endmodule
