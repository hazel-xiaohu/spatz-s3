module \$_AND_ (input A, input B, output Y);
AND2_X1 _TECHMAP_REPLACE_ (.A1(A), .A2(B), .ZN(Y));
endmodule

module \$_OR_ (input A, input B, output Y);
OR2_X1 _TECHMAP_REPLACE_ (.A1(A), .A2(B), .ZN(Y));
endmodule

module \$_XOR_ (input A, input B, output Y);
XOR2_X1 _TECHMAP_REPLACE_ (.A(A), .B(B), .Z(Y));
endmodule

module \$_MUX_ (input A, input B, input S, output Y);
MUX2_X1 _TECHMAP_REPLACE_ (.A(A), .B(B), .S(S), .Z(Y));
endmodule

module \$_NOT_ (input A, output Y);
INV_X1 _TECHMAP_REPLACE_ (.A(A), .ZN(Y));
endmodule
