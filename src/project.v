`default_nettype none

module tt_um_example (
    input  wire [7:0] ui_in,    // Dedicated inputs
    output wire [7:0] uo_out,   // Dedicated outputs
    input  wire [7:0] uio_in,   // IOs: Input path
    output wire [7:0] uio_out,  // IOs: Output path
    output wire [7:0] uio_oe,   // IOs: Enable path (1=output, 0=input)
    input  wire       ena,      // always 1 when the design is powered
    input  wire       clk,      // clock
    input  wire       rst_n     // reset_n - low to reset
);

  // Configure uio pins as inputs
  assign uio_out = 8'b0;
  assign uio_oe  = 8'b0;

  // Convert active-low reset (rst_n) to active-high reset (rst) for your design
  wire rst = !rst_n;
  wire _unused = &{ena, 1'b0};

  // Control signals mapped to uio_in pins
  wire enable    = uio_in[0];
  wire clear_acc = uio_in[1];
  wire shift_in  = uio_in[2];
  wire shift_out = uio_in[3];

  // Shift registers to feed 32-bit a_in and 32-bit b_in from 8-bit ui_in
  reg [31:0] a_in_reg;
  reg [31:0] b_in_reg;
  reg [287:0] c_out_reg;
  wire [287:0] c_out_wire;

  always @(posedge clk) begin
    if (rst) begin
      a_in_reg  <= 32'd0;
      b_in_reg  <= 32'd0;
      c_out_reg <= 288'd0;
    end else begin
      if (shift_in) begin
        a_in_reg <= {a_in_reg[23:0], ui_in};
        b_in_reg <= {b_in_reg[23:0], a_in_reg[31:24]};
      end
      if (shift_out) begin
        c_out_reg <= {8'd0, c_out_reg[287:8]};
      end else begin
        c_out_reg <= c_out_wire;
      end
    end
  end

  // Output lowest 8 bits of shifted accumulator bus
  assign uo_out = c_out_reg[7:0];

  // Instantiate your 4x4 Systolic Array
  systolic_array #(
      .N(4),
      .DATA_WIDTH(8),
      .ACC_WIDTH(18)
  ) u_systolic_array (
      .clk(clk),
      .rst(rst),
      .enable(enable),
      .clear_acc(clear_acc),
      .a_in(a_in_reg),
      .b_in(b_in_reg),
      .c_out(c_out_wire)
  );

endmodule

// =========================================================================
// YOUR PROCESSING ELEMENT MODULE
// =========================================================================
module processing_element #(
    parameter DATA_WIDTH = 8,
    parameter ACC_WIDTH  = 18
)(
    input wire clk,
    input wire rst,

    input wire enable,
    input wire clear_acc,

    input wire signed [DATA_WIDTH-1:0] a_in,
    input wire signed [DATA_WIDTH-1:0] b_in,

    output reg signed [DATA_WIDTH-1:0] a_out,
    output reg signed [DATA_WIDTH-1:0] b_out,

    output reg signed [ACC_WIDTH-1:0] acc_out
);

    wire signed [(2*DATA_WIDTH)-1:0] product;

    assign product = a_in * b_in;

    always @(posedge clk) begin
        if (rst) begin
            a_out   <= 0;
            b_out   <= 0;
            acc_out <= 0;
        end else begin
            a_out <= a_in;
            b_out <= b_in;

            if (clear_acc)
                acc_out <= 0;
            else if (enable)
                acc_out <= acc_out + product;
        end
    end

endmodule

// =========================================================================
// YOUR DELAY LINE MODULE
// =========================================================================
module delay_line #(
    parameter WIDTH = 8,
    parameter DEPTH = 1
)(
    input wire clk,
    input wire rst,
    input wire enable,
    input wire [WIDTH-1:0] data_in,
    output wire [WIDTH-1:0] data_out,
    output wire valid_out
);

    generate
        if (DEPTH == 1) begin : ONE_STAGE
            reg [WIDTH-1:0] data_reg;
            reg valid_reg;

            always @(posedge clk) begin
                if (rst) begin
                    data_reg <= 0;
                    valid_reg <= 0;
                end else begin
                    data_reg <= data_in;
                    valid_reg <= enable;
                end
            end

            assign data_out = data_reg;
            assign valid_out = valid_reg;
        end
        else begin : MULTI_STAGE
            reg [WIDTH*DEPTH-1:0] data_pipe;
            reg [DEPTH-1:0] valid_pipe;

            always @(posedge clk) begin
                if (rst) begin
                    data_pipe <= 0;
                    valid_pipe <= 0;
                end else begin
                    data_pipe <= {
                        data_pipe[WIDTH*(DEPTH-1)-1:0],
                        data_in
                    };
                    valid_pipe <= {
                        valid_pipe[DEPTH-2:0],
                        enable
                    };
                end
            end

            assign data_out = data_pipe[WIDTH*DEPTH-1:WIDTH*(DEPTH-1)];
            assign valid_out = valid_pipe[DEPTH-1];
        end
    endgenerate

endmodule

// =========================================================================
// YOUR SYSTOLIC ARRAY MODULE
// =========================================================================
module systolic_array #(
    parameter N = 4,
    parameter DATA_WIDTH = 8,
    parameter ACC_WIDTH = 18
)(
    input wire clk,
    input wire rst,
    input wire enable,
    input wire clear_acc,
    input wire [N*DATA_WIDTH-1:0] a_in,
    input wire [N*DATA_WIDTH-1:0] b_in,
    output wire [N*N*ACC_WIDTH-1:0] c_out
);

    wire signed [DATA_WIDTH-1:0] a_bus [0:N-1][0:N];
    wire signed [DATA_WIDTH-1:0] b_bus [0:N][0:N-1];
    wire a_valid [0:N-1][0:N];
    wire b_valid [0:N][0:N-1];
    wire signed [DATA_WIDTH-1:0] a_skew [0:N-1];
    wire signed [DATA_WIDTH-1:0] b_skew [0:N-1];
    wire a_skew_valid [0:N-1];
    wire b_skew_valid [0:N-1];
    wire [N*N*ACC_WIDTH-1:0] c_bus;

    assign c_out = c_bus;

    genvar i;
    generate
        for (i = 0; i < N; i = i + 1) begin : INPUT_SKEW
            if (i == 0) begin : NO_DELAY
                assign a_skew[i] = a_in[i*DATA_WIDTH +: DATA_WIDTH];
                assign b_skew[i] = b_in[i*DATA_WIDTH +: DATA_WIDTH];
                assign a_skew_valid[i] = enable;
                assign b_skew_valid[i] = enable;
            end
            else begin : ADD_DELAY
                delay_line #(
                    .WIDTH(DATA_WIDTH),
                    .DEPTH(i)
                ) A_DELAY (
                    .clk(clk),
                    .rst(rst),
                    .enable(enable),
                    .data_in(a_in[i*DATA_WIDTH +: DATA_WIDTH]),
                    .data_out(a_skew[i]),
                    .valid_out(a_skew_valid[i])
                );

                delay_line #(
                    .WIDTH(DATA_WIDTH),
                    .DEPTH(i)
                ) B_DELAY (
                    .clk(clk),
                    .rst(rst),
                    .enable(enable),
                    .data_in(b_in[i*DATA_WIDTH +: DATA_WIDTH]),
                    .data_out(b_skew[i]),
                    .valid_out(b_skew_valid[i])
                );
            end
        end
    endgenerate

    genvar j;
    generate
        for (j = 0; j < N; j = j + 1) begin : BOUNDARIES
            assign a_bus[j][0] = a_skew[j];
            assign a_valid[j][0] = a_skew_valid[j];
            assign b_bus[0][j] = b_skew[j];
            assign b_valid[0][j] = b_skew_valid[j];
        end
    endgenerate

    genvar r, c;
    generate
        for (r = 0; r < N; r = r + 1) begin : ROW
            for (c = 0; c < N; c = c + 1) begin : COL
                reg a_valid_out;
                reg b_valid_out;
                wire pe_enable;
                wire signed [ACC_WIDTH-1:0] pe_acc_out;

                assign pe_enable = a_valid[r][c] && b_valid[r][c];

                processing_element #(
                    .DATA_WIDTH(DATA_WIDTH),
                    .ACC_WIDTH(ACC_WIDTH)
                ) PE (
                    .clk(clk),
                    .rst(rst),
                    .enable(pe_enable),
                    .clear_acc(clear_acc),
                    .a_in(a_bus[r][c]),
                    .b_in(b_bus[r][c]),
                    .a_out(a_bus[r][c+1]),
                    .b_out(b_bus[r+1][c]),
                    .acc_out(pe_acc_out)
                );

                assign c_bus[(r*N+c)*ACC_WIDTH +: ACC_WIDTH] = pe_acc_out;

                always @(posedge clk) begin
                    if (rst) begin
                        a_valid_out <= 0;
                        b_valid_out <= 0;
                    end else begin
                        a_valid_out <= a_valid[r][c];
                        b_valid_out <= b_valid[r][c];
                    end
                end

                assign a_valid[r][c+1] = a_valid_out;
                assign b_valid[r+1][c] = b_valid_out;
            end
        end
    endgenerate

endmodule
