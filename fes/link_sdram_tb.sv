// SPDX-License-Identifier: GPL-3.0-or-later
// Drive the two cartridge and two work RAM clients, plus the save writer.
`timescale 1ps/1ps
module link_sdram_tb;
    // The fitted system clock is 100.666667 MHz. DQ returns after 5.5 ns
    // and is registered by the capture clock 7.4 ns after the system edge.
    localparam PERIOD = 9934;
    localparam ROM = 196608;
    localparam CHILD = 9437184;
    reg clk = 0, init = 1, capture = 0, linked = 0;
    always #(PERIOD/2) clk = !clk;
    always @(clk) capture <= #7400 clk;
    wire [12:0] row;
    wire [1:0] bank, mask;
    wire [15:0] dq;
    wire cs, ras, cas, we, dram_clk, cke;
    reg [1:0] cr = 0, wr = 0;
    wire [1:0] ca, wa;
    reg [24:0] cart[2];
    reg [56:0] work[2];
    wire cart_req, cart_ack, work_req, work_ack;
    wire [24:0] cart_addr;
    wire [23:0] work_addr;
    wire [31:0] work_data, work_result;
    wire work_read;
    wire [63:0] cart_result;
    reg [23:0] sd_addr = 0;
    reg [15:0] sd_data = 0;
    reg sd_req = 0, sd_read = 0;
    wire sd_ack;
    wire [15:0] sd_result;
    fes_link_mux #(.WIDTH(25)) rom_mux (
        .clk(clk), .reset(init), .req_a(cr[0]), .req_b(cr[1]),
        .payload_a(cart[0]), .payload_b(cart[1]), .ready_a(ca[0]), .ready_b(ca[1]),
        .request(cart_req), .payload(cart_addr), .ready(cart_ack)
    );
    fes_link_mux #(.WIDTH(57)) work_mux (
        .clk(clk), .reset(init), .req_a(wr[0]), .req_b(wr[1]),
        .payload_a(work[0]), .payload_b(work[1]), .ready_a(wa[0]), .ready_b(wa[1]),
        .request(work_req), .payload({work_read,work_addr,work_data}), .ready(work_ack)
    );
    sdram dut(
        .clk(clk), .init(init), .linked(linked), .clk_capture(capture),
        .SDRAM_DQ(dq), .SDRAM_A(row), .SDRAM_BA(bank),
        .SDRAM_DQML(mask[0]), .SDRAM_DQMH(mask[1]),
        .SDRAM_nCS(cs), .SDRAM_nRAS(ras), .SDRAM_nCAS(cas),
        .SDRAM_nWE(we), .SDRAM_CLK(dram_clk), .SDRAM_CKE(cke),
        .ch1_addr({cart_addr,1'b0}), .ch1_rnw(1'b1), .ch1_din(16'd0),
        .ch1_dout(cart_result), .ch1_req(cart_req), .ch1_ready(cart_ack),
        .ch2_addr({1'b0,work_addr,1'b0}), .ch2_rnw(work_read), .ch2_din(work_data),
        .ch2_dout(work_result), .ch2_req(work_req), .ch2_ready(work_ack),
        .ch3_addr(sd_addr), .ch3_rnw(sd_read), .ch3_din(sd_data),
        .ch3_dout(sd_result), .ch3_req(sd_req), .ch3_ready(sd_ack)
    );
    wire [15:0] returned;
    wire drive;
    wire [31:0] violations, refreshes, columns;
    wire [15:0] dq_return;
    assign #5500 dq_return = returned;
    assign dq = drive ? dq_return : 16'hzzzz;
    fes_sdram_chip #(.CLK_PS(PERIOD), .T_INIT_PS(100000000), .EXPECT_EMRS(1)) chip (
        .clk(dram_clk), .cke(cke), .cs_n(cs), .ras_n(ras), .cas_n(cas), .we_n(we),
        .ba(bank), .a(row), .dqm(mask), .dq_in(dq), .dq_in_oe(dut.dq_oe),
        .dq_out(returned), .drive(drive), .fault(4'd0), .violations(violations),
        .refreshes(refreshes), .columns(columns), .activates()
    );
    // 80 clocks cover all three channels twice (both players can be
    // waiting) plus a refresh. This is a starvation test, not a game budget.
    integer max_c = 0, max_w = 0, max_sd = 0;
    task automatic work_access(input integer p, input integer a, input bit rd, input [31:0] value);
        integer latency;
        begin
            @(negedge clk);
            work[p] = {rd, a[23:0], value};
            wr[p] = 1;
            @(negedge clk);
            wr[p] = 0;
            latency = 0;
            while (!wa[p]) begin
                @(negedge clk);
                latency++;
                if (latency > 80) $fatal(1,"work starvation %d",p);
            end
            if (latency > max_w) max_w = latency;
            if (rd && work_result !== value) $fatal(1,"P%0d work @%h got %h expected %h",p,a,work_result,value);
        end
    endtask
    function automatic [31:0] contents(input integer i);
        contents = 32'h94FE37DD * (i+1);
    endfunction
    task automatic stream_rom(input integer p);
        integer i, pos, latency;
        begin
            for (i=0;i<4096;i++) begin
                @(negedge clk);
                pos = (i*37 + p*531) % 1024;
                cart[p] = 25'(ROM + pos);
                cr[p] = 1;
                @(negedge clk);
                cr[p] = 0;
                latency = 0;
                while (!ca[p]) begin
                    @(negedge clk);
                    latency++;
                    if (latency > 80) $fatal(1,"ROM starvation %d",p);
                end
                if (latency > max_c) max_c = latency;
                if (cart_result[31:0] !== contents(pos)) $fatal(1,"P%0d ROM got %h expected %h",p,cart_result[31:0],contents(pos));
                @(negedge clk);
                if (cart_result[63:32] !== contents(pos^1)) $fatal(1,"P%0d second word",p);
            end
        end
    endtask
    task automatic stream_work(input integer p);
        integer i, loc;
        reg [31:0] value;
        begin
            for (i=0;i<2048;i++) begin
                loc = p*CHILD + 131072 + (i*9929 % 65536);
                value = contents(i) ^ (p*32'hFFFFFFFF);
                work_access(p,loc,0,value);
                work_access(p,loc,1,value);
            end
        end
    endtask
    task automatic stream_sd(input bit readback);
        integer i, latency;
        begin
            for (i=0;i<256;i++) begin
                @(negedge clk);
                sd_addr = 24'(i*257);
                sd_data = 16'hFA73 ^ 16'(i*193);
                sd_read = readback;
                sd_req = 1;
                @(negedge clk);
                sd_req = 0;
                latency = 0;
                while (!sd_ack) begin
                    @(negedge clk);
                    latency++;
                    if (latency > 80) $fatal(1,"backup starvation");
                end
                if (latency > max_sd) max_sd = latency;
                if (readback && sd_data !== sd_result) $fatal(1,"backup %d got %h expected %h",i,sd_result,sd_data);
            end
        end
    endtask
    integer prior;
    initial begin
        repeat (8) @(negedge clk);
        init = 0;
        repeat (12200) @(negedge clk);
        for (int i=0;i<1024;i++) work_access(0, ROM + i, 0, contents(i));
        stream_sd(0);
        linked = 1;
        // P2 save traffic on the same offsets must never alter P1.
        for (int i=0;i<256;i++) begin
            work_access(1, CHILD+i*514, 0, 32'hFFFFFFFF);
            work_access(1, CHILD+i*514+1, 0, 32'hFFFFFFFF);
        end
        fork
            stream_rom(0);
            stream_rom(1);
            stream_work(0);
            stream_work(1);
            stream_sd(1);
        join
        stream_sd(1);
        // 1024 ROM words and 512 private words written, 256 backup
        // pairs written then read twice, 8192 ROM bursts and 4096
        // work-memory writes and reads. Each write takes two commands.
        if (columns != 24576) $fatal(1,"column tally %0d",columns);
        prior = refreshes;
        repeat (int'(64'd64000000000 / 64'(PERIOD))) @(negedge clk);
        if (violations != 0 || refreshes-prior < 8192) $fatal(1,"violations %d refresh %d", violations,refreshes-prior);
        $display("PASS %0d columns, latencies %0d/%0d/%0d, %0d refreshes/64ms",columns,max_c,max_w,max_sd,refreshes-prior);
        $finish;
    end
endmodule
