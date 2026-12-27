`timescale 1ns/1ps

module altdpram #(
    parameter indata_aclr = "OFF",
    parameter indata_reg = "INCLOCK",
    parameter intended_device_family = "Cyclone V",
    parameter lpm_type = "altdpram",
    parameter outdata_aclr = "OFF",
    parameter outdata_reg = "UNREGISTERED",
    parameter ram_block_type = "AUTO",
    parameter rdaddress_aclr = "OFF",
    parameter rdaddress_reg = "UNREGISTERED",
    parameter rdcontrol_aclr = "OFF",
    parameter rdcontrol_reg = "UNREGISTERED",
    parameter read_during_write_mode_mixed_ports = "DONT_CARE",
    parameter width = 8,
    parameter widthad = 8,
    parameter width_byteena = 1,
    parameter wraddress_aclr = "OFF",
    parameter wraddress_reg = "INCLOCK",
    parameter wrcontrol_aclr = "OFF",
    parameter wrcontrol_reg = "INCLOCK"
) (
    input                   inclock,
    input                   outclock,
    input      [width-1:0]  data,
    input      [widthad-1:0] rdaddress,
    input      [widthad-1:0] wraddress,
    input                   wren,
    output     [width-1:0]  q,
    input tri0              aclr,
    input      [width_byteena-1:0] byteena,
    input tri1              inclocken,
    input tri1              outclocken,
    input tri0              rdaddressstall,
    input tri1              rden,
    input tri0              sclr,
    input tri0              wraddressstall
);
    // Quartus primitives treat omitted optional controls as enabled/bypassed.
    // Use tri0/tri1 port defaults instead of pullup/pulldown primitives so
    // the module stays importable by circt-verilog.

    localparam DEPTH = (1 << widthad);
    localparam BYTE_WIDTH = (width_byteena > 0) ? ((width + width_byteena - 1) / width_byteena) : width;

    reg [width-1:0] mem [0:DEPTH-1];
    reg [width-1:0] read_word;
    reg [width-1:0] write_data_reg;
    reg [widthad-1:0] write_address_reg;
    reg write_enable_reg;
    reg [width_byteena-1:0] write_byteena_reg;
    // Clear the visible words in one event without resetting the RAM array.
    // An uninitialized flag leaves any preloaded data visible.
    reg [DEPTH-1:0] cleared;

    wire effective_aclr = (aclr === 1'b1);
    wire effective_sclr = (sclr === 1'b1);
    wire effective_inclocken = (inclocken === 1'b0) ? 1'b0 : 1'b1;
    wire effective_outclocken = (outclocken === 1'b0) ? 1'b0 : 1'b1;
    wire effective_rdaddressstall = (rdaddressstall === 1'b1);
    wire effective_wraddressstall = (wraddressstall === 1'b1);
    wire effective_rden = (rden === 1'b0) ? 1'b0 : 1'b1;
    wire [width_byteena-1:0] effective_byteena;
    wire [widthad-1:0] effective_write_address = write_address_reg;

    function [width-1:0] apply_byteena;
        input [width-1:0] prior_word;
        input [width-1:0] next_word;
        input [width_byteena-1:0] mask;
        integer byte_index;
        begin
            apply_byteena = prior_word;
            if (width_byteena <= 1) begin
                apply_byteena = next_word;
            end else begin
                for (byte_index = 0; byte_index < width_byteena; byte_index = byte_index + 1) begin
                    if (mask[byte_index]) begin
                        apply_byteena[(byte_index * BYTE_WIDTH) +: BYTE_WIDTH] =
                            next_word[(byte_index * BYTE_WIDTH) +: BYTE_WIDTH];
                    end
                end
            end
        end
    endfunction

    function [width_byteena-1:0] sanitize_byteena;
        input [width_byteena-1:0] raw_mask;
        integer byte_index;
        begin
            for (byte_index = 0; byte_index < width_byteena; byte_index = byte_index + 1) begin
                sanitize_byteena[byte_index] = (raw_mask[byte_index] === 1'b0) ? 1'b0 : 1'b1;
            end
        end
    endfunction

    assign effective_byteena = sanitize_byteena(byteena);

    wire advance = effective_inclocken && !effective_wraddressstall;
    wire commit_write = advance && write_enable_reg;
    wire [width-1:0] prior_word = (cleared[effective_write_address] === 1'b1)
        ? {width{1'b0}} : mem[effective_write_address];
    wire [width-1:0] next_word = apply_byteena(prior_word, write_data_reg, write_byteena_reg);

    always @(posedge inclock) begin
        if (!effective_aclr && !effective_sclr && commit_write)
            mem[effective_write_address] <= next_word;
    end

    always @(posedge inclock or posedge aclr) begin
        if (aclr) begin
            cleared <= {DEPTH{1'b1}};
            write_data_reg <= {width{1'b0}};
            write_address_reg <= {widthad{1'b0}};
            write_enable_reg <= 1'b0;
            write_byteena_reg <= {width_byteena{1'b1}};
        end else if (effective_sclr) begin
            cleared <= {DEPTH{1'b1}};
            write_data_reg <= {width{1'b0}};
            write_address_reg <= {widthad{1'b0}};
            write_enable_reg <= 1'b0;
            write_byteena_reg <= {width_byteena{1'b1}};
        end else if (advance) begin
            if (write_enable_reg)
                cleared[effective_write_address] <= 1'b0;
            write_data_reg <= data;
            write_address_reg <= wraddress;
            write_enable_reg <= wren;
            write_byteena_reg <= effective_byteena;
        end
    end

    always @* begin
        read_word = {width{1'b0}};
        if (effective_outclocken && !effective_rdaddressstall && effective_rden) begin
            read_word = (cleared[rdaddress] === 1'b1) ? {width{1'b0}} : mem[rdaddress];
            if (commit_write && (rdaddress == effective_write_address))
                read_word = next_word;
        end
    end

    assign q = read_word;
endmodule
