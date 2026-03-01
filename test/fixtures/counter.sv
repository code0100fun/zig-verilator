// Simple 8-bit counter for testing clocked module support.
module counter (
    input  logic       clk,
    input  logic       rst,
    input  logic       en,
    output logic [7:0] count
);

    always_ff @(posedge clk) begin
        if (rst)
            count <= 8'h00;
        else if (en)
            count <= count + 8'h01;
    end

endmodule
