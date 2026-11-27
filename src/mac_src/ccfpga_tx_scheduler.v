module ccfpga_tx_scheduler #(
   parameter PATTERN_WIDTH = 128,
   parameter PATTERN_BYTES = PATTERN_WIDTH/8,
   parameter SKP_WIDTH     = 32,
   parameter DATA_BYTES    = 8,
   parameter DATA_WIDTH    = DATA_BYTES*8
)(
   input wire                  clk,
   input wire                  reset,

   input wire                  send_OS_trigger,
   input wire                  send_IDLE_trigger,
   input wire                  OS_type,
   input wire            [7:0] received_Link,
   input wire            [7:0] received_Lane,
   input wire            [7:0] received_Ctrl,

   input wire                  data_valid,
   input wire [DATA_WIDTH-1:0] data,
   input wire [DATA_BYTES-1:0] datak,

   output reg [DATA_WIDTH-1:0] txdata_reg,
   output reg [DATA_BYTES-1:0] txdatak_reg,
   output reg                  txdata_is_OS,
   output reg                  txdata_is_SKP,
   output reg                  txdata_is_IDLE,
   output reg                  txdata_is_data,
   output reg                  OS_sent,
   output reg                  IDLE_sent
);

   localparam COM = 8'hBC;
   localparam SKP = 8'h1C;
   localparam PAD = 8'hF7;
   localparam ID1 = 8'h4A;
   localparam ID2 = 8'h45;

   localparam OS_LAST  = PATTERN_WIDTH / DATA_WIDTH - 1;
   localparam SKP_LAST = (SKP_WIDTH > DATA_WIDTH) ? SKP_WIDTH / DATA_WIDTH - 1 : 0;

   localparam COUNT_MIN   = (1180 - 1)/DATA_BYTES + 1;
   localparam COUNT_WIDTH = $clog2(COUNT_MIN) + 1;

   localparam [2:0] SEL_NONE = 3'd0,
                    SEL_DATA = 3'd1,
                    SEL_OS   = 3'd2,
                    SEL_SKP  = 3'd3,
                    SEL_IDLE = 3'd4;

   wire [PATTERN_WIDTH-1:0] pattern;
   wire [PATTERN_BYTES-1:0] pattern_k;

   assign pattern   = OS_type == 1'b0 ? {{10{ID1}}, received_Ctrl, 8'h02, 8'h00, received_Lane, received_Link, COM} :
                                        {{10{ID2}}, received_Ctrl, 8'h02, 8'h00, received_Lane, received_Link, COM};
   assign pattern_k = {{(PATTERN_BYTES-3){1'b0}}, received_Lane == PAD, received_Link == PAD, 1'b1};

   reg [$clog2(OS_LAST+1):0] os_step;
   reg   [PATTERN_WIDTH-1:0] pattern_reg;
   reg   [PATTERN_BYTES-1:0] pattern_k_reg;

   wire  [PATTERN_WIDTH-1:0] cur_pattern   = (os_step == 0) ? pattern   : pattern_reg;
   wire  [PATTERN_BYTES-1:0] cur_pattern_k = (os_step == 0) ? pattern_k : pattern_k_reg;
   wire     [DATA_WIDTH-1:0] os_word       = cur_pattern[DATA_WIDTH * os_step +: DATA_WIDTH];
   wire     [DATA_BYTES-1:0] os_word_k     = cur_pattern_k[DATA_BYTES * os_step +: DATA_BYTES];

   reg [COUNT_WIDTH-1:0] s_count;
   reg             [3:0] number_of_queued_SKP;
   reg [$clog2(SKP_LAST+1):0] skp_step;

   wire SKP_count_inc = s_count == COUNT_MIN;
   wire SKP_pending   = number_of_queued_SKP != 4'b0 || SKP_count_inc;

   always @(posedge clk or posedge reset) begin
      if (reset)
         s_count <= {COUNT_WIDTH{1'b0}};
      else if (SKP_count_inc)
         s_count <= {COUNT_WIDTH{1'b0}};
      else
         s_count <= s_count + 1'b1;
   end

   reg [2:0] sel;

   always @(*) begin
      if (os_step != 0)
         sel = SEL_OS;
      else if (skp_step != 0)
         sel = SEL_SKP;
      else if (data_valid)
         sel = SEL_DATA;
      else if (SKP_pending)
         sel = SEL_SKP;
      else if (send_OS_trigger)
         sel = SEL_OS;
      else if (send_IDLE_trigger)
         sel = SEL_IDLE;
      else
         sel = SEL_NONE;
   end

   wire [SKP_WIDTH-1:0] SKP_OS = {SKP, SKP, SKP, COM};

   reg [DATA_WIDTH-1:0] skp_word;
   reg [DATA_BYTES-1:0] skp_word_k;
   reg            [3:0] skp_queue_next;

   generate
      if (DATA_WIDTH >= 2*SKP_WIDTH) begin : g_skp_wide
         localparam [3:0] SKP_PER_WORD = DATA_WIDTH / SKP_WIDTH;
         always @(*) begin
            skp_word   = {(DATA_WIDTH/SKP_WIDTH){SKP_OS}};
            skp_word_k = {DATA_BYTES{1'b1}};
            if (number_of_queued_SKP >= SKP_PER_WORD)
               skp_queue_next = number_of_queued_SKP - SKP_PER_WORD + SKP_count_inc;
            else
               skp_queue_next = 4'b0;
         end
      end else if (DATA_WIDTH >= SKP_WIDTH) begin : g_skp_single
         always @(*) begin
            skp_word   = {DATA_WIDTH{1'b0}};
            skp_word_k = {DATA_BYTES{1'b0}};
            skp_word[SKP_WIDTH-1:0]   = SKP_OS;
            skp_word_k[SKP_WIDTH/8-1:0] = {(SKP_WIDTH/8){1'b1}};
            if (number_of_queued_SKP != 0)
               skp_queue_next = number_of_queued_SKP - 1'b1 + SKP_count_inc;
            else
               skp_queue_next = 4'b0;
         end
      end else begin : g_skp_multi
         always @(*) begin
            skp_word   = SKP_OS[DATA_WIDTH * skp_step +: DATA_WIDTH];
            skp_word_k = {DATA_BYTES{1'b1}};
            if (skp_step == SKP_LAST)
               skp_queue_next = number_of_queued_SKP + SKP_count_inc - 1'b1;
            else
               skp_queue_next = number_of_queued_SKP + SKP_count_inc;
         end
      end
   endgenerate

   always @(posedge clk or posedge reset) begin
      if (reset) begin
         txdata_reg           <= {DATA_WIDTH{1'b0}};
         txdatak_reg          <= {DATA_BYTES{1'b0}};
         txdata_is_OS         <= 1'b0;
         txdata_is_SKP        <= 1'b0;
         txdata_is_IDLE       <= 1'b0;
         txdata_is_data       <= 1'b0;
         OS_sent              <= 1'b0;
         IDLE_sent            <= 1'b0;
         os_step              <= 0;
         skp_step             <= 0;
         pattern_reg          <= {PATTERN_WIDTH{1'b0}};
         pattern_k_reg        <= {PATTERN_BYTES{1'b0}};
         number_of_queued_SKP <= 4'b0;
      end else begin
         txdata_is_OS   <= sel == SEL_OS;
         txdata_is_SKP  <= sel == SEL_SKP;
         txdata_is_IDLE <= sel == SEL_IDLE;
         txdata_is_data <= sel == SEL_DATA;
         OS_sent        <= sel == SEL_OS && os_step == OS_LAST;
         IDLE_sent      <= sel == SEL_IDLE;

         case (sel)
            SEL_DATA: begin
               txdata_reg  <= data;
               txdatak_reg <= datak;
            end
            SEL_OS: begin
               txdata_reg  <= os_word;
               txdatak_reg <= os_word_k;
            end
            SEL_SKP: begin
               txdata_reg  <= skp_word;
               txdatak_reg <= skp_word_k;
            end
            default: begin
               txdata_reg  <= {DATA_WIDTH{1'b0}};
               txdatak_reg <= {DATA_BYTES{1'b0}};
            end
         endcase

         if (sel == SEL_OS) begin
            if (os_step == 0) begin
               pattern_reg   <= pattern;
               pattern_k_reg <= pattern_k;
            end
            os_step <= (os_step == OS_LAST) ? 0 : os_step + 1'b1;
         end

         if (sel == SEL_SKP) begin
            skp_step             <= (skp_step == SKP_LAST) ? 0 : skp_step + 1'b1;
            number_of_queued_SKP <= skp_queue_next;
         end else begin
            number_of_queued_SKP <= number_of_queued_SKP + SKP_count_inc;
         end
      end
   end

endmodule
