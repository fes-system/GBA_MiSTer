// SPDX-License-Identifier: GPL-3.0-or-later
// Native scan-out and single-outstanding SDRAM request arbitration.
module pair_tb;
    reg clk = 0, reset = 1;
    always #5 clk = ~clk;
    reg a = 0, b = 0, ack = 0;
    wire ack_a, ack_b, request;
    reg [7:0] pa, pb;
    wire [7:0] payload;
    fes_link_mux #(.WIDTH(8)) mux (
        .clk(clk), .reset(reset), .req_a(a), .req_b(b),
        .payload_a(pa), .payload_b(pb), .ready_a(ack_a), .ready_b(ack_b),
        .request(request), .payload(payload), .ready(ack)
    );
    wire [15:0] address;
    reg [17:0] pixel_a;
    wire [17:0] pixel_b;
    wire [17:0] rgb;
    wire hs, vs, de, ce;
    always @(posedge clk) begin
        pixel_a <= {2'b01, address};
    end
    reg [15:0] waddr = 0;
    reg wr = 0, linked = 0, flush = 1, prepared = 0;
    reg [14:0] blend;
    wire [14:0] previous;
    fes_link_frame store (
        .clock(clk), .reset(flush), .linked(linked),
        .blend_addr(waddr), .blend_data(blend), .blend_write(wr),
        .previous(previous), .child_addr(waddr), .child_data({2'b10, waddr}),
        .child_write(wr), .display_addr(address), .pixel(pixel_b)
    );

    initial begin
        @(negedge clk);
        flush = 0;
        wr = 1;
        blend = 15'h1567;
        for (integer i = 0; i < 38400; i++) begin
            waddr = i;
            @(negedge clk);
            if (previous !== 0 || pixel_b !== 0) $fatal(1,"invalid initial frame");
        end
        waddr = 1234;
        blend = 15'h7654;
        @(negedge clk);
        if (previous !== 15'h1567) $fatal(1,"lost old blend pixel");
        wr = 0;
        @(negedge clk);
        if (previous !== 15'h7654) $fatal(1,"lost new blend pixel");
        flush = 1;
        linked = 1;
        @(negedge clk);
        flush = 0;
        wr = 1;
        for (integer i = 0; i < 38400; i++) begin
            waddr = i;
            @(negedge clk);
            if (pixel_b !== 0 || previous !== 0) $fatal(1,"history leaked into P2");
        end
        wr = 0;
        prepared = 1;
    end
    fes_link_video video (
        .clock(clk), .enable(!reset), .address(address),
        .pixel_a(pixel_a), .pixel_b(pixel_b),
        .rgb(rgb), .hs(hs), .vs(vs), .de(de), .ce(ce)
    );

    task automatic accept(input [7:0] expected, input integer delay);
        begin
            while (!request) @(negedge clk);
            if (payload !== expected) $fatal(1,"wrong arbitration");
            repeat (delay) begin
                @(negedge clk);
                if (request || payload !== expected) $fatal(1,"payload changed before ack");
            end
            ack = 1;
            #1;
            if ({ack_a, ack_b} !== (expected[7] ? 2'b01 : 2'b10)) $fatal(1,"misrouted reply");
            @(negedge clk);
            ack = 0;
        end
    endtask
    reg done = 0;
    initial begin
        wait(prepared);
        repeat (3) @(negedge clk);
        reset = 0;
        a = 1; b = 1; pa = 8'h11; pb = 8'hA2;
        @(negedge clk);
        a = 0; b = 0;
        accept(8'h11, 6);
        // P1 asks again as arbitration resumes. P2 was already waiting.
        a = 1; pa = 8'h22;
        @(negedge clk);
        a = 0;
        accept(8'hA2, 4);
        fork
            accept(8'h22, 8);
            begin
                repeat (3) @(negedge clk);
                b = 1; pb = 8'hB3;
                @(negedge clk);
                b = 0;
            end
        join
        accept(8'hB3, 5);
        done = 1;
    end

    integer x = 0, y = 0, cycles = 0, n = 0;
    reg [17:0] expected;
    always @(negedge clk) if (!reset) begin
        if (address >= 38400) $fatal(1,"invalid panel address");
        if (done && (request || ack_a || ack_b)) $fatal(1,"duplicate transaction");
        if (ce) begin
            if ((x != 0 || y != 0) && cycles != 4) $fatal(1,"wrong enable spacing");
            cycles = 0;
            if (de !== (x < 480 && y < 270)) $fatal(1,"wrong active video");
            if (de) begin
                expected = 0;
                if (y >= 55 && y < 215) begin
                    expected[17:16] = x < 240 ? 2'b01 : 2'b10;
                    expected[15:0] = (y-55)*240 + (x%240);
                    n = n + 1;
                end
                if (rgb !== expected) $fatal(1,"pixel %d,%d = %h, want %h",x,y,rgb,expected);
            end
            x = x + 1;
            if (x == 684) begin
                x = 0;
                y = y + 1;
            end
            if (y == 308) begin
                if (!done || n != 2*38400) $fatal(1,"missing data");
                $display("PASS: solo history, P1+P2 grants, acknowledgments, all 76800 pixels, 480x270 raster");
                $finish;
            end
        end
        cycles = cycles + 1;
    end
    initial #10000000 $fatal(1,"timeout");
endmodule
