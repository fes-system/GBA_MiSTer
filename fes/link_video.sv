// SPDX-License-Identifier: GPL-3.0-or-later
// 480 by 270 at the shell's 16:9 aspect keeps *both* 240 by 160 panels
// square-pixel, even on a 16:9 HDMI screen. Black padding is 55 lines
// above and below. 684 * 308 * 4 = 399 * 264 * 8 video clocks per frame,
// exactly the existing single-GBA cadence.
module fes_link_video (
    input wire clock, enable,
    output wire [15:0] address,
    input wire [17:0] pixel_a, pixel_b,
    output reg [17:0] rgb,
    output reg hs, vs, de, ce
);
    reg [1:0] div = 0;
    reg [9:0] x = 0;
    reg [8:0] y = 0;
    reg [15:0] line = 0;
    wire picture = y >= 55 && y < 215;
    wire second = x >= 240;
    wire [9:0] column = second ? x - 10'd240 : x;
    assign address = picture && x < 480 ? line + column : 16'd0;

    always @(posedge clock) begin
        ce <= 0;
        if (!enable) begin
            x <= 0;
            y <= 0;
            line <= 0;
            div <= 0;
            {hs, vs, de} <= 0;
        end else begin
            div <= div + 1'd1;
            // Each synchronous framebuffer has had three clocks to read.
            if (&div) begin
                ce <= 1;
                hs <= x >= 540 && x < 588;
                vs <= y >= 280 && y < 283;
                de <= x < 480 && y < 270;
                rgb <= picture ? (second ? pixel_b : pixel_a) : 18'd0;
                if (x == 683) begin
                    x <= 0;
                    y <= y == 307 ? 0 : y + 1'd1;
                    if (y == 307) line <= 0;
                    else if (picture) line <= line + 16'd240;
                end else x <= x + 1'd1;
            end
        end
    end
endmodule
