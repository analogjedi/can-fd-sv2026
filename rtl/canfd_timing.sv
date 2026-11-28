// Segment lengths and synchronization jump widths are in controller clocks.
// The BRS and CRC delimiter bits can use different timing before and after
// their sample. A bit boundary starts the next pre-sample segment.
module canfd_timing #(
    parameter integer NOM_PRE=72, NOM_POST=24, NOM_SJW=8,
    parameter integer DATA_PRE=18, DATA_POST=6, DATA_SJW=2
)(
    input logic clk, rst, falling, hard_sync, resync_enable, positive_resync_enable,
    input logic sampled_recessive, fast_after_sample, force_nominal,
    output logic sample, boundary, fast
);
    localparam integer MAX_PRE = NOM_PRE > DATA_PRE ? NOM_PRE : DATA_PRE;
    localparam integer MAX_POST = NOM_POST > DATA_POST ? NOM_POST : DATA_POST;
    localparam integer MAX_SEG = MAX_PRE > MAX_POST ? MAX_PRE : MAX_POST;
    localparam integer W = $clog2(2*MAX_SEG+2);
    logic [W-1:0] left;
    logic post, synchronized_since_sample;
    wire [W-1:0] pre_len = fast ? DATA_PRE : NOM_PRE;
    wire [W-1:0] jump = fast ? DATA_SJW : NOM_SJW;

    // left is the number of *clock edges including this one* to the next
    // event. At an edge one clock after boundary, the phase error is +1.
    // At an edge on the boundary, left==1 in post and the error is zero.
    wire [W-1:0] late_clocks = pre_len - left + 1'b1;
    wire [W-1:0] extension = late_clocks < jump ? late_clocks : jump;
    wire usable_edge = falling && sampled_recessive && resync_enable && !synchronized_since_sample;
    wire extend_pre = !post && usable_edge && positive_resync_enable;
    wire shorten_post = post && usable_edge;
    wire return_nominal = force_nominal && fast && post;

    assign sample = !rst && !hard_sync && !post && left == 1 && !extend_pre;
    assign boundary = !rst && !hard_sync && post &&
                      (return_nominal ? NOM_POST == 1 :
                       left == 1 || (shorten_post && left-1'b1 <= jump));

    always_ff @(posedge clk) begin
        if (rst || hard_sync) begin
            post <= 0;
            fast <= 0;
            left <= NOM_PRE;
            synchronized_since_sample <= 1;
        end else begin
            if (sample) synchronized_since_sample <= 0;
            else if (extend_pre || shorten_post) synchronized_since_sample <= 1;

            if (return_nominal) begin
                // The receiver signals a detected fault one clock after the
                // sample. Consume that first clock of nominal phase segment 2.
                fast <= 0;
                post <= NOM_POST > 1;
                left <= NOM_POST > 1 ? NOM_POST - 1 : NOM_PRE;
            end else if (sample) begin
                fast <= fast_after_sample;
                post <= 1;
                left <= fast_after_sample ? DATA_POST : NOM_POST;
            end else if (boundary) begin
                left <= pre_len;
                post <= 0;
            end else if (extend_pre) begin
                left <= left - 1'b1 + extension;
            end else if (shorten_post) begin
                left <= left - 1'b1 - jump;
            end else left <= left - 1'b1;
        end
    end
endmodule
