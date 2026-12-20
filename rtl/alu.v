module alu (
    input [31:0] a,
    input [31:0] b,
    input [3:0] alu_control,
    output reg [31:0] result,
    output zero
);
    // Zero flag
    assign zero = (result == 32'b0);

    // ALU control signals
    parameter ALU_AND = 4'b0000;
    parameter ALU_OR  = 4'b0001;
    parameter ALU_ADD = 4'b0010;
    parameter ALU_XOR = 4'b0011;
    parameter ALU_SLTU = 4'b0101; // Set Less Than Unsigned
    parameter ALU_SUB = 4'b0110;
    parameter ALU_SLT = 4'b0111;
    parameter ALU_SLL = 4'b1000;
    parameter ALU_SRL = 4'b1001;
    parameter ALU_SRA = 4'b1010;
    parameter ALU_NOR = 4'b1100;
    //parameter ALU_NAND = 4'b1101; // Uncomment if NAND is needed

    // ALU operations
    always_comb begin
        case (alu_control)
            ALU_AND: result = a & b; // AND
            ALU_OR:  result = a | b; // OR
            ALU_ADD: result = a + b; // ADD
            ALU_XOR: result = a ^ b; // XOR
            ALU_SUB: result = a - b; // SUBTRACT
            ALU_SLT: result = ($signed(a) < $signed(b)) ? 32'b1 : 32'b0; // SLT (Set Less Than)
            ALU_SLTU: result = (a < b) ? 32'b1 : 32'b0; // SLTU (Set Less Than Unsigned)
            ALU_SLL: result = a << b[4:0]; // Shift Left Logical
            ALU_SRL: result = a >> b[4:0]; // Shift Right Logical
            ALU_SRA: result = $signed(a) >>> b[4:0]; // Shift Right Arithmetic
            ALU_NOR: result = ~(a | b); // NOR

            default: result = 32'b0; // Default case
        endcase
    end

endmodule
