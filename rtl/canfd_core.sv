// Single-clock CAN CC / ISO FD node. One pending TX transaction and one
// backpressured RX mailbox. can_rx is the bus level reported by the PHY.
module canfd_core #(
    parameter integer NOM_PRE=72, NOM_POST=24, NOM_SJW=8,
    parameter integer DATA_PRE=18, DATA_POST=6, DATA_SJW=2,
    parameter bit TDC_ENABLE=1
)(
    input logic clk,rst,can_rx, output logic can_tx,
    input logic tx_valid, output logic tx_ready,
    input logic [28:0] tx_id, input logic tx_ide,tx_fdf,tx_brs,tx_rtr,
    input logic [3:0] tx_dlc, input logic [511:0] tx_data,
    output logic tx_done,rx_valid, input logic rx_ready,
    output logic [28:0] rx_id, output logic rx_ide,rx_fdf,rx_brs,rx_rtr,rx_esi,
    output logic [3:0] rx_dlc, output logic [511:0] rx_data,
    output logic bus_off,error_passive,rx_overrun,error_event,
    output logic [8:0] tx_error_count, output logic [7:0] rx_error_count
);
    typedef enum logic [3:0] {INTEGRATE, IDLE, FRAME, FLAG_START, FLAG_BITS,
        DELIMITER, INTERMISSION, RECOVERY} mode_t;
    mode_t mode;
    (* ASYNC_REG="TRUE" *) logic rx_meta, bus_bit;
    logic sample,boundary,fast;
    logic previous_bus, sampled_bit;
    logic pending, sender, waiting_sof, drive_control;
    logic [28:0] mid;
    logic mide,mfd,mbrs,mrtr;
    logic [3:0] mdlc;
    logic [511:0] mdata;
    logic tx_bit,tx_arb,tx_ack,tx_brs_bit,tx_delim,tx_eof,tx_busy;
    logic rx_ack,rx_brs_bit,rx_delim,rx_eof,rx_busy,parsed,parse_error,rx_res;
    logic [28:0] rid;
    logic ride,rfd,rbrs,rremote,resi;
    logic [3:0] rdlc;
    logic [511:0] rdata;
    logic [3:0] count, suspend_bits;
    logic [6:0] recovery_groups;
    logic active_flag, passive_ack_exception, overload, fault_sender;
    logic previous_flag_bit, first_delimiter_bit;
    wire tx_res, tx_arb_stuff, tdc_active, tdc_error;
    logic [3:0] dominant_run;
    logic hold_tx, late_ack, ack_seen, ack_extension;
    logic suppress_delivery;

    always_ff @(posedge clk) begin
        if (rst) begin
            rx_meta<=1; bus_bit<=1; previous_bus<=1; sampled_bit<=1;
        end else begin
            rx_meta<=can_rx; bus_bit<=rx_meta; previous_bus<=bus_bit;
            if (sample) sampled_bit <= (tdc_active && tx_delim) || bus_bit;
        end
    end

    wire falling = previous_bus && !bus_bit;
    wire start_edge = mode==IDLE && falling;
    wire third_intermission = mode==INTERMISSION && count==2;
    wire integrating = mode==INTEGRATE || mode==RECOVERY;
    wire integration_edge = integrating && falling;
    wire intermission_edge = mode==INTERMISSION && count!=0 && sampled_bit && falling;
    wire hard_sync = start_edge || integration_edge || intermission_edge ||
                     (mode==FRAME && !sender && rx_res && sampled_bit && falling);
    wire join_early_sof = third_intermission && sample && !bus_bit && pending && suspend_bits==0;
    wire launch = (mode==IDLE && pending && suspend_bits==0 && bus_bit && boundary) || join_early_sof;
    wire lose = mode==FRAME && sender && sample && tx_arb && tx_bit && !bus_bit;
    wire ack_missing = tx_ack && bus_bit && (!mfd || late_ack);
    wire accept_extra_ack = mfd && ack_seen && !ack_extension && !bus_bit;
    wire mismatch = tx_ack ? ack_missing : ((tx_bit!=bus_bit) && !accept_extra_ack);
    wire tx_fault = mode==FRAME && sender && sample && (tdc_active ? tdc_error : mismatch) && !lose;
    wire ack_drive_error = sample && rx_ack && bus_bit;
    wire rx_fault = mode==FRAME && !sender && (parse_error || ack_drive_error);
    wire rx_start = sample && !bus_bit &&
                    ((mode==FRAME && waiting_sof) || third_intermission);
    wire advance_tx = boundary && tx_busy && !hold_tx;
    wire end_flag = mode==FLAG_BITS && sample && count==5 &&
                    (active_flag || bus_bit==previous_flag_bit);
    wire fast_next = mode==FRAME && !tx_fault && !ack_drive_error &&
        ((sender ? tx_delim : rx_delim) ? 1'b0 :
         ((sender ? tx_brs_bit : rx_brs_bit) ? bus_bit : fast));

    canfd_timing #(.NOM_PRE(NOM_PRE),.NOM_POST(NOM_POST),.NOM_SJW(NOM_SJW),
        .DATA_PRE(DATA_PRE),.DATA_POST(DATA_POST),.DATA_SJW(DATA_SJW)) timing(
        .clk,.rst,.falling,.hard_sync,.resync_enable(mode==FRAME && !(sender && fast)),
        .positive_resync_enable(can_tx),
        .sampled_recessive(sampled_bit),.fast_after_sample(fast_next),
        .force_nominal(mode==FRAME && !sender && parse_error),.sample,.boundary,.fast);

    canfd_tdc tdc(.clk,.rst,.enable(TDC_ENABLE && mode==FRAME && sender && mfd && mbrs),
        .res_bit(tx_res),.tx_bit,.bus_bit,.rx_falling(falling),.fast,.sample,
        .active(tdc_active),.sample_error(tdc_error));

    canfd_tx tx(.clk,.rst,.start(launch),.advance(advance_tx),
        .abort(bus_off || lose || (boundary && mode==FLAG_START)),.id(mid),.ide(mide),.fdf(mfd),
        .brs(mbrs),.esi(error_passive),.rtr(mrtr),.dlc(mdlc),.data(mdata),
        .bit_out(tx_bit),.res_bit(tx_res),.arbitration_stuff(tx_arb_stuff),.arbitration(tx_arb),.ack_slot(tx_ack),.brs_bit(tx_brs_bit),
        .crc_delim(tx_delim),.eof_last(tx_eof),.busy(tx_busy));
    canfd_rx rx(.clk,.rst,.start(rx_start),.sample(sample && mode==FRAME),
        .bit_in(bus_bit),.abort(mode==FLAG_START || (sender && tx_ack)),
        .ack_slot(rx_ack),.brs_bit(rx_brs_bit),.crc_delim(rx_delim),.eof_last(rx_eof),
        .busy(rx_busy),.valid(parsed),.error(parse_error),.id(rid),.ide(ride),
        .fdf(rfd),.brs(rbrs),.esi(resi),.rtr(rremote),.dlc(rdlc),.data(rdata),.res_bit(rx_res));

    // Register the transceiver output so LUT propagation skew at a field
    // transition cannot produce an extra edge on the wire.
    always_ff @(posedge clk) begin
        if (bus_off || rst) can_tx <= 1;
        else can_tx <= tx_busy ? tx_bit : drive_control;
    end
    assign bus_off = mode==RECOVERY;
    assign error_passive = tx_error_count>=128 || rx_error_count>=128;
    assign tx_ready = !pending && !bus_off && !rst;

    // Frame rejected by the host mailbox still participates normally in ACK.
    always_ff @(posedge clk) begin
        rx_overrun<=0;
        if (rst) begin
            rx_valid<=0;
            {rx_id,rx_ide,rx_fdf,rx_brs,rx_rtr,rx_esi,rx_dlc,rx_data}<='0;
        end else begin
            if (rx_ready) rx_valid<=0;
            if (parsed && !suppress_delivery) begin
                if (!rx_valid || rx_ready) begin
                    rx_valid<=1;
                    {rx_id,rx_ide,rx_fdf,rx_brs,rx_rtr,rx_esi,rx_dlc,rx_data}
                        <= {rid,ride,rfd,rbrs,rremote,resi,rdlc,rdata};
                end else rx_overrun<=1;
            end
        end
    end

    function automatic [7:0] add_rec(input logic [7:0] val,input logic [3:0] amount);
        add_rec = val > 8'hff-amount ? 8'hff : val+amount;
    endfunction
    task automatic fault_increment(input logic transmitting);
        if (transmitting) tx_error_count <= tx_error_count>=248 ? 9'd256 : tx_error_count+9'd8;
        else rx_error_count <= add_rec(rx_error_count,8);
    endtask

    always_ff @(posedge clk) begin
        tx_done<=0; error_event<=0;
        if (rst) begin
            mode<=INTEGRATE; pending<=0; sender<=0; waiting_sof<=0; drive_control<=1;
            tx_error_count<=0; rx_error_count<=0;
            count<=0; suspend_bits<=0; recovery_groups<=0; dominant_run<=0;
            ack_seen<=0; late_ack<=0; ack_extension<=0; hold_tx<=0;
            active_flag<=0; passive_ack_exception<=0; overload<=0;
            previous_flag_bit<=1; fault_sender<=0; suppress_delivery<=0;
        end else begin
            if (tx_valid && tx_ready) begin
                pending<=1;
                {mid,mide,mfd,mbrs,mrtr,mdlc,mdata} <=
                    {tx_id,tx_ide,tx_fdf,tx_fdf && tx_brs,!tx_fdf && tx_rtr,tx_dlc,tx_data};
            end
            if (boundary) begin
                drive_control <= !(mode==FRAME && !sender && rx_ack);
                hold_tx<=0;
                if (mode==FLAG_START || mode==FLAG_BITS) drive_control<=!active_flag;
            end
            if (tx_error_count>=256 && mode!=RECOVERY) begin
                mode<=RECOVERY; pending<=0; sender<=0; drive_control<=1;
                count<=0; recovery_groups<=0;
            end else case (mode)
                INTEGRATE,RECOVERY: if (integration_edge) count<=0;
                else if (sample) begin
                    if (!bus_bit) count<=0;
                    else if (count==10) begin
                        count<=0;
                        if (mode==INTEGRATE || recovery_groups==127) begin
                            mode<=IDLE; tx_error_count<=0; rx_error_count<=0;
                            suspend_bits<=0;
                        end else recovery_groups<=recovery_groups+1'b1;
                    end else count<=count+1'b1;
                end
                IDLE: begin
                    if (sample && suspend_bits!=0) suspend_bits<=suspend_bits-1'b1;
                    if (start_edge || launch) begin
                        mode<=FRAME; waiting_sof<=1; sender<=launch;
                        suppress_delivery<=launch;
                        late_ack<=0; ack_seen<=0; ack_extension<=0;
                        suspend_bits<=0;
                    end
                end
                FRAME: begin
                    if (sample && waiting_sof) begin
                        waiting_sof<=0;
                        if (bus_bit && !sender) mode<=IDLE;
                    end
                    if (lose) begin
                        sender<=0; suppress_delivery<=0;
                    end else if (rx_fault || tx_fault) begin
                        mode<=FLAG_START; active_flag<=!error_passive;
                        overload<=0; fault_sender<=sender; error_event<=1;
                        passive_ack_exception<=sender && ack_missing && error_passive;
                        if (sender) begin
                            if (!(ack_missing && error_passive) && !(tx_arb_stuff && tx_bit && !bus_bit))
                                fault_increment(1);
                        end else rx_error_count<=add_rec(rx_error_count,1);
                    end else if (sample && sender) begin
                        if (mfd && tx_ack && bus_bit) begin
                            hold_tx<=1; late_ack<=1;
                        end
                        if (tx_ack && !bus_bit) ack_seen<=1;
                        else if (accept_extra_ack) begin
                            hold_tx<=1; ack_extension<=1; ack_seen<=0;
                        end else ack_seen<=0;
                        if (tx_eof) begin
                            tx_done<=1; pending<=0; sender<=0; mode<=INTERMISSION; count<=0;
                            if (error_passive) suspend_bits<=8;
                            if (tx_error_count!=0) tx_error_count<=tx_error_count-1'b1;
                        end
                    end else if (parsed) begin
                        count<=0;
                        if (rx_error_count>=128) rx_error_count<=127;
                        else if (rx_error_count!=0) rx_error_count<=rx_error_count-1'b1;
                        if (!sampled_bit) begin
                            mode<=FLAG_START; overload<=1; active_flag<=1; fault_sender<=0;
                            passive_ack_exception<=0;
                        end else mode<=INTERMISSION;
                    end
                end
                FLAG_START: if (boundary) begin
                    mode<=FLAG_BITS; count<=0; dominant_run<=0; sender<=0;
                    previous_flag_bit<=!active_flag;
                end
                FLAG_BITS: if (sample) begin
                    previous_flag_bit<=bus_bit;
                    if (active_flag && bus_bit) begin
                        fault_increment(fault_sender); count<=0;
                    end else if (end_flag) begin
                        mode<=DELIMITER; count<=0; first_delimiter_bit<=1;
                        dominant_run<=0;
                    end else if (!active_flag && previous_flag_bit!=bus_bit) count<=1;
                    else count<=count+1'b1;
                    if (passive_ack_exception && !bus_bit) begin
                        fault_increment(1); passive_ack_exception<=0;
                    end
                end
                DELIMITER: if (sample) begin
                    first_delimiter_bit<=0;
                    if (!bus_bit && count==0) begin
                        if (first_delimiter_bit && !fault_sender && !overload)
                            fault_increment(0);
                        if (dominant_run==7) begin
                            fault_increment(fault_sender); dominant_run<=0;
                        end else dominant_run<=dominant_run+1'b1;
                    end else if (!bus_bit) begin
                        overload<=count==7; active_flag<=count==7 || !error_passive;
                        passive_ack_exception<=0; mode<=FLAG_START;
                        if (count!=7) begin
                            error_event<=1;
                            if (fault_sender) fault_increment(1);
                            else rx_error_count<=add_rec(rx_error_count,1);
                        end
                    end else if (count==7) begin
                        mode<=INTERMISSION; count<=0;
                        if (fault_sender && error_passive) suspend_bits<=8;
                    end else count<=count+1'b1;
                end
                INTERMISSION: if (sample) begin
                    if (third_intermission) begin
                        if (bus_bit) mode<=IDLE;
                        else begin
                            // A SOF here consumes the third intermission bit.
                            // Receiving this frame ends any previous TX suspend.
                            mode<=FRAME;
                            suspend_bits<=0;
                        end
                        waiting_sof<=0; sender<=join_early_sof; suppress_delivery<=join_early_sof;
                        late_ack<=0; ack_seen<=0; ack_extension<=0;
                        count<=0;
                    end else if (!bus_bit) begin
                        mode<=FLAG_START; overload<=1; active_flag<=1; fault_sender<=0;
                        passive_ack_exception<=0;
                    end else count<=count+1'b1;
                end
                default: mode<=INTEGRATE;
            endcase
        end
    end
endmodule
