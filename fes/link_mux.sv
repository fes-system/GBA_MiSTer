// SPDX-License-Identifier: GPL-3.0-or-later
// Each GBA emits one request pulse, holds its address/data until ready,
// and has at most one outstanding access per channel. Issue one pulse to
// the SDRAM controller and hold its payload stable until that channel
// replies. The other client's pulse can arrive on any clock, even on ack.
module fes_link_mux #(
    parameter integer WIDTH = 25
) (
    input wire clk, reset,
    input wire req_a, req_b,
    input wire [WIDTH-1:0] payload_a, payload_b,
    output wire ready_a, ready_b,
    output reg request,
    output reg [WIDTH-1:0] payload,
    input wire ready
);
    reg waiting_a, waiting_b, active, owner;
    wire a = req_a | waiting_a;
    wire b = req_b | waiting_b;
    wire choose_b = b && (!a || !owner);

    assign ready_a = ready && active && !owner && !reset;
    assign ready_b = ready && active &&  owner && !reset;

    always @(posedge clk) begin
        request <= 0;
        if (reset) begin
            active <= 0;
            owner <= 1;
            waiting_a <= 0;
            waiting_b <= 0;
        end else begin
            waiting_a <= a;
            waiting_b <= b;
            if (active) begin
                if (ready) active <= 0;
            end else if (a || b) begin
                active <= 1;
                owner <= choose_b;
                request <= 1;
                payload <= choose_b ? payload_b : payload_a;
                waiting_a <= choose_b && a;
                waiting_b <= !choose_b && b;
            end
        end
    end
endmodule
