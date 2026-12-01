;; Native WebP codecs: VP8 lossy keyframes (RFC 6386), VP8L lossless
;; bitstreams, and ALPH alpha planes.
module core.math.parse.data.vp8(decode, encode, coeff_update_probs, decode_alpha, decode_lossless, encode_lossless)
use core
use core.tbuf
use core.dict
use core.math.parse.data.huffman as huffman

def _kf_bmode_prob = [
   231, 120, 48, 89, 115, 113, 120, 152, 112, 152, 179, 64, 126, 170, 118, 46, 70, 95, 175, 69, 143, 80, 85, 82,
   72, 155, 103, 56, 58, 10, 171, 218, 189, 17, 13, 152, 144, 71, 10, 38, 171, 213, 144, 34, 26, 114, 26, 17,
   163, 44, 195, 21, 10, 173, 121, 24, 80, 195, 26, 62, 44, 64, 85, 170, 46, 55, 19, 136, 160, 33, 206, 71,
   63, 20, 8, 114, 114, 208, 12, 9, 226, 81, 40, 11, 96, 182, 84, 29, 16, 36, 134, 183, 89, 137, 98, 101,
   106, 165, 148, 72, 187, 100, 130, 157, 111, 32, 75, 80, 66, 102, 167, 99, 74, 62, 40, 234, 128, 41, 53, 9,
   178, 241, 141, 26, 8, 107, 104, 79, 12, 27, 217, 255, 87, 17, 7, 74, 43, 26, 146, 73, 166, 49, 23, 157,
   65, 38, 105, 160, 51, 52, 31, 115, 128, 87, 68, 71, 44, 114, 51, 15, 186, 23, 47, 41, 14, 110, 182, 183,
   21, 17, 194, 66, 45, 25, 102, 197, 189, 23, 18, 22, 88, 88, 147, 150, 42, 46, 45, 196, 205, 43, 97, 183,
   117, 85, 38, 35, 179, 61, 39, 53, 200, 87, 26, 21, 43, 232, 171, 56, 34, 51, 104, 114, 102, 29, 93, 77,
   107, 54, 32, 26, 51, 1, 81, 43, 31, 39, 28, 85, 171, 58, 165, 90, 98, 64, 34, 22, 116, 206, 23, 34,
   43, 166, 73, 68, 25, 106, 22, 64, 171, 36, 225, 114, 34, 19, 21, 102, 132, 188, 16, 76, 124, 62, 18, 78,
   95, 85, 57, 50, 48, 51, 193, 101, 35, 159, 215, 111, 89, 46, 111, 60, 148, 31, 172, 219, 228, 21, 18, 111,
   112, 113, 77, 85, 179, 255, 38, 120, 114, 40, 42, 1, 196, 245, 209, 10, 25, 109, 100, 80, 8, 43, 154, 1,
   51, 26, 71, 88, 43, 29, 140, 166, 213, 37, 43, 154, 61, 63, 30, 155, 67, 45, 68, 1, 209, 142, 78, 78,
   16, 255, 128, 34, 197, 171, 41, 40, 5, 102, 211, 183, 4, 1, 221, 51, 50, 17, 168, 209, 192, 23, 25, 82,
   125, 98, 42, 88, 104, 85, 117, 175, 82, 95, 84, 53, 89, 128, 100, 113, 101, 45, 75, 79, 123, 47, 51, 128,
   81, 171, 1, 57, 17, 5, 71, 102, 57, 53, 41, 49, 115, 21, 2, 10, 102, 255, 166, 23, 6, 38, 33, 13,
   121, 57, 73, 26, 1, 85, 41, 10, 67, 138, 77, 110, 90, 47, 114, 101, 29, 16, 10, 85, 128, 101, 196, 26,
   57, 18, 10, 102, 102, 213, 34, 20, 43, 117, 20, 15, 36, 163, 128, 68, 1, 26, 138, 31, 36, 171, 27, 166,
   38, 44, 229, 67, 87, 58, 169, 82, 115, 26, 59, 179, 63, 59, 90, 180, 59, 166, 93, 73, 154, 40, 40, 21,
   116, 143, 209, 34, 39, 175, 57, 46, 22, 24, 128, 1, 54, 17, 37, 47, 15, 16, 183, 34, 223, 49, 45, 183,
   46, 17, 33, 183, 6, 98, 15, 32, 183, 65, 32, 73, 115, 28, 128, 23, 128, 205, 40, 3, 9, 115, 51, 192,
   18, 6, 223, 87, 37, 9, 115, 59, 77, 64, 21, 47, 104, 55, 44, 218, 9, 54, 53, 130, 226, 64, 90, 70,
   205, 40, 41, 23, 26, 57, 54, 57, 112, 184, 5, 41, 38, 166, 213, 30, 34, 26, 133, 152, 116, 10, 32, 134,
   75, 32, 12, 51, 192, 255, 160, 43, 51, 39, 19, 53, 221, 26, 114, 32, 73, 255, 31, 9, 65, 234, 2, 15,
   1, 118, 73, 88, 31, 35, 67, 102, 85, 55, 186, 85, 56, 21, 23, 111, 59, 205, 45, 37, 192, 55, 38, 70,
   124, 73, 102, 1, 34, 98, 102, 61, 71, 37, 34, 53, 31, 243, 192, 69, 60, 71, 38, 73, 119, 28, 222, 37,
   68, 45, 128, 34, 1, 47, 11, 245, 171, 62, 17, 19, 70, 146, 85, 55, 62, 70, 75, 15, 9, 9, 64, 255,
   184, 119, 16, 37, 43, 37, 154, 100, 163, 85, 160, 1, 63, 9, 92, 136, 28, 64, 32, 201, 85, 86, 6, 28,
   5, 64, 255, 25, 248, 1, 56, 8, 17, 132, 137, 255, 55, 116, 128, 58, 15, 20, 82, 135, 57, 26, 121, 40,
   164, 50, 31, 137, 154, 133, 25, 35, 218, 51, 103, 44, 131, 131, 123, 31, 6, 158, 86, 40, 64, 135, 148, 224,
   45, 183, 128, 22, 26, 17, 131, 240, 154, 14, 1, 209, 83, 12, 13, 54, 192, 255, 68, 47, 28, 45, 16, 21,
   91, 64, 222, 7, 1, 197, 56, 21, 39, 155, 60, 138, 23, 102, 213, 85, 26, 85, 85, 128, 128, 32, 146, 171,
   18, 11, 7, 63, 144, 171, 4, 4, 246, 35, 27, 10, 146, 174, 171, 12, 26, 128, 190, 80, 35, 99, 180, 80,
   126, 54, 45, 85, 126, 47, 87, 176, 51, 41, 20, 32, 101, 75, 128, 139, 118, 146, 116, 128, 85, 56, 41, 15,
   176, 236, 85, 37, 9, 62, 146, 36, 19, 30, 171, 255, 97, 27, 20, 71, 30, 17, 119, 118, 255, 17, 18, 138,
   101, 38, 60, 138, 55, 70, 43, 26, 142, 138, 45, 61, 62, 219, 1, 81, 188, 64, 32, 41, 20, 117, 151, 142,
   20, 21, 163, 112, 19, 12, 61, 195, 128, 48, 4, 24
]
def _coeff_update_probs = [
   255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
   255, 255, 255, 255, 255, 255, 255, 255, 255, 176, 246, 255, 255, 255, 255, 255, 255, 255, 255, 255, 223, 241, 252, 255,
   255, 255, 255, 255, 255, 255, 255, 249, 253, 253, 255, 255, 255, 255, 255, 255, 255, 255, 255, 244, 252, 255, 255, 255,
   255, 255, 255, 255, 255, 234, 254, 254, 255, 255, 255, 255, 255, 255, 255, 255, 253, 255, 255, 255, 255, 255, 255, 255,
   255, 255, 255, 255, 246, 254, 255, 255, 255, 255, 255, 255, 255, 255, 239, 253, 254, 255, 255, 255, 255, 255, 255, 255,
   255, 254, 255, 254, 255, 255, 255, 255, 255, 255, 255, 255, 255, 248, 254, 255, 255, 255, 255, 255, 255, 255, 255, 251,
   255, 254, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 253, 254,
   255, 255, 255, 255, 255, 255, 255, 255, 251, 254, 254, 255, 255, 255, 255, 255, 255, 255, 255, 254, 255, 254, 255, 255,
   255, 255, 255, 255, 255, 255, 255, 254, 253, 255, 254, 255, 255, 255, 255, 255, 255, 250, 255, 254, 255, 254, 255, 255,
   255, 255, 255, 255, 254, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
   255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
   217, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 225, 252, 241, 253, 255, 255, 254, 255, 255, 255, 255, 234, 250,
   241, 250, 253, 255, 253, 254, 255, 255, 255, 255, 254, 255, 255, 255, 255, 255, 255, 255, 255, 255, 223, 254, 254, 255,
   255, 255, 255, 255, 255, 255, 255, 238, 253, 254, 254, 255, 255, 255, 255, 255, 255, 255, 255, 248, 254, 255, 255, 255,
   255, 255, 255, 255, 255, 249, 254, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
   255, 255, 255, 255, 253, 255, 255, 255, 255, 255, 255, 255, 255, 255, 247, 254, 255, 255, 255, 255, 255, 255, 255, 255,
   255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 253, 254, 255, 255, 255, 255, 255, 255, 255, 255, 252,
   255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 254, 254,
   255, 255, 255, 255, 255, 255, 255, 255, 253, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
   255, 255, 255, 255, 255, 255, 255, 254, 253, 255, 255, 255, 255, 255, 255, 255, 255, 250, 255, 255, 255, 255, 255, 255,
   255, 255, 255, 255, 254, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
   255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
   186, 251, 250, 255, 255, 255, 255, 255, 255, 255, 255, 234, 251, 244, 254, 255, 255, 255, 255, 255, 255, 255, 251, 251,
   243, 253, 254, 255, 254, 255, 255, 255, 255, 255, 253, 254, 255, 255, 255, 255, 255, 255, 255, 255, 236, 253, 254, 255,
   255, 255, 255, 255, 255, 255, 255, 251, 253, 253, 254, 254, 255, 255, 255, 255, 255, 255, 255, 254, 254, 255, 255, 255,
   255, 255, 255, 255, 255, 254, 254, 254, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
   255, 255, 255, 255, 254, 255, 255, 255, 255, 255, 255, 255, 255, 255, 254, 254, 255, 255, 255, 255, 255, 255, 255, 255,
   255, 254, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 254,
   255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
   255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
   255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
   255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
   255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
   248, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 250, 254, 252, 254, 255, 255, 255, 255, 255, 255, 255, 248, 254,
   249, 253, 255, 255, 255, 255, 255, 255, 255, 255, 253, 253, 255, 255, 255, 255, 255, 255, 255, 255, 246, 253, 253, 255,
   255, 255, 255, 255, 255, 255, 255, 252, 254, 251, 254, 254, 255, 255, 255, 255, 255, 255, 255, 254, 252, 255, 255, 255,
   255, 255, 255, 255, 255, 248, 254, 253, 255, 255, 255, 255, 255, 255, 255, 255, 253, 255, 254, 254, 255, 255, 255, 255,
   255, 255, 255, 255, 251, 254, 255, 255, 255, 255, 255, 255, 255, 255, 245, 251, 254, 255, 255, 255, 255, 255, 255, 255,
   255, 253, 253, 254, 255, 255, 255, 255, 255, 255, 255, 255, 255, 251, 253, 255, 255, 255, 255, 255, 255, 255, 255, 252,
   253, 254, 255, 255, 255, 255, 255, 255, 255, 255, 255, 254, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 252, 255,
   255, 255, 255, 255, 255, 255, 255, 255, 249, 255, 254, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 254, 255, 255,
   255, 255, 255, 255, 255, 255, 255, 255, 253, 255, 255, 255, 255, 255, 255, 255, 255, 250, 255, 255, 255, 255, 255, 255,
   255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
   255, 255, 254, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255
]

fn coeff_update_probs() list {
   "Returns the normative VP8 coefficient-probability update flag probabilities."
   _coeff_update_probs
}
def _default_coeff_probs = [
   128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128,
   128, 128, 128, 128, 128, 128, 128, 128, 128, 253, 136, 254, 255, 228, 219, 128, 128, 128, 128, 128, 189, 129, 242, 255,
   227, 213, 255, 219, 128, 128, 128, 106, 126, 227, 252, 214, 209, 255, 255, 128, 128, 128, 1, 98, 248, 255, 236, 226,
   255, 255, 128, 128, 128, 181, 133, 238, 254, 221, 234, 255, 154, 128, 128, 128, 78, 134, 202, 247, 198, 180, 255, 219,
   128, 128, 128, 1, 185, 249, 255, 243, 255, 128, 128, 128, 128, 128, 184, 150, 247, 255, 236, 224, 128, 128, 128, 128,
   128, 77, 110, 216, 255, 236, 230, 128, 128, 128, 128, 128, 1, 101, 251, 255, 241, 255, 128, 128, 128, 128, 128, 170,
   139, 241, 252, 236, 209, 255, 255, 128, 128, 128, 37, 116, 196, 243, 228, 255, 255, 255, 128, 128, 128, 1, 204, 254,
   255, 245, 255, 128, 128, 128, 128, 128, 207, 160, 250, 255, 238, 128, 128, 128, 128, 128, 128, 102, 103, 231, 255, 211,
   171, 128, 128, 128, 128, 128, 1, 152, 252, 255, 240, 255, 128, 128, 128, 128, 128, 177, 135, 243, 255, 234, 225, 128,
   128, 128, 128, 128, 80, 129, 211, 255, 194, 224, 128, 128, 128, 128, 128, 1, 1, 255, 128, 128, 128, 128, 128, 128,
   128, 128, 246, 1, 255, 128, 128, 128, 128, 128, 128, 128, 128, 255, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128,
   198, 35, 237, 223, 193, 187, 162, 160, 145, 155, 62, 131, 45, 198, 221, 172, 176, 220, 157, 252, 221, 1, 68, 47,
   146, 208, 149, 167, 221, 162, 255, 223, 128, 1, 149, 241, 255, 221, 224, 255, 255, 128, 128, 128, 184, 141, 234, 253,
   222, 220, 255, 199, 128, 128, 128, 81, 99, 181, 242, 176, 190, 249, 202, 255, 255, 128, 1, 129, 232, 253, 214, 197,
   242, 196, 255, 255, 128, 99, 121, 210, 250, 201, 198, 255, 202, 128, 128, 128, 23, 91, 163, 242, 170, 187, 247, 210,
   255, 255, 128, 1, 200, 246, 255, 234, 255, 128, 128, 128, 128, 128, 109, 178, 241, 255, 231, 245, 255, 255, 128, 128,
   128, 44, 130, 201, 253, 205, 192, 255, 255, 128, 128, 128, 1, 132, 239, 251, 219, 209, 255, 165, 128, 128, 128, 94,
   136, 225, 251, 218, 190, 255, 255, 128, 128, 128, 22, 100, 174, 245, 186, 161, 255, 199, 128, 128, 128, 1, 182, 249,
   255, 232, 235, 128, 128, 128, 128, 128, 124, 143, 241, 255, 227, 234, 128, 128, 128, 128, 128, 35, 77, 181, 251, 193,
   211, 255, 205, 128, 128, 128, 1, 157, 247, 255, 236, 231, 255, 255, 128, 128, 128, 121, 141, 235, 255, 225, 227, 255,
   255, 128, 128, 128, 45, 99, 188, 251, 195, 217, 255, 224, 128, 128, 128, 1, 1, 251, 255, 213, 255, 128, 128, 128,
   128, 128, 203, 1, 248, 255, 255, 128, 128, 128, 128, 128, 128, 137, 1, 177, 255, 224, 255, 128, 128, 128, 128, 128,
   253, 9, 248, 251, 207, 208, 255, 192, 128, 128, 128, 175, 13, 224, 243, 193, 185, 249, 198, 255, 255, 128, 73, 17,
   171, 221, 161, 179, 236, 167, 255, 234, 128, 1, 95, 247, 253, 212, 183, 255, 255, 128, 128, 128, 239, 90, 244, 250,
   211, 209, 255, 255, 128, 128, 128, 155, 77, 195, 248, 188, 195, 255, 255, 128, 128, 128, 1, 24, 239, 251, 218, 219,
   255, 205, 128, 128, 128, 201, 51, 219, 255, 196, 186, 128, 128, 128, 128, 128, 69, 46, 190, 239, 201, 218, 255, 228,
   128, 128, 128, 1, 191, 251, 255, 255, 128, 128, 128, 128, 128, 128, 223, 165, 249, 255, 213, 255, 128, 128, 128, 128,
   128, 141, 124, 248, 255, 255, 128, 128, 128, 128, 128, 128, 1, 16, 248, 255, 255, 128, 128, 128, 128, 128, 128, 190,
   36, 230, 255, 236, 255, 128, 128, 128, 128, 128, 149, 1, 255, 128, 128, 128, 128, 128, 128, 128, 128, 1, 226, 255,
   128, 128, 128, 128, 128, 128, 128, 128, 247, 192, 255, 128, 128, 128, 128, 128, 128, 128, 128, 240, 128, 255, 128, 128,
   128, 128, 128, 128, 128, 128, 1, 134, 252, 255, 255, 128, 128, 128, 128, 128, 128, 213, 62, 250, 255, 255, 128, 128,
   128, 128, 128, 128, 55, 93, 255, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128,
   128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128,
   202, 24, 213, 235, 186, 191, 220, 160, 240, 175, 255, 126, 38, 182, 232, 169, 184, 228, 174, 255, 187, 128, 61, 46,
   138, 219, 151, 178, 240, 170, 255, 216, 128, 1, 112, 230, 250, 199, 191, 247, 159, 255, 255, 128, 166, 109, 228, 252,
   211, 215, 255, 174, 128, 128, 128, 39, 77, 162, 232, 172, 180, 245, 178, 255, 255, 128, 1, 52, 220, 246, 198, 199,
   249, 220, 255, 255, 128, 124, 74, 191, 243, 183, 193, 250, 221, 255, 255, 128, 24, 71, 130, 219, 154, 170, 243, 182,
   255, 255, 128, 1, 182, 225, 249, 219, 240, 255, 224, 128, 128, 128, 149, 150, 226, 252, 216, 205, 255, 171, 128, 128,
   128, 28, 108, 170, 242, 183, 194, 254, 223, 255, 255, 128, 1, 81, 230, 252, 204, 203, 255, 192, 128, 128, 128, 123,
   102, 209, 247, 188, 196, 255, 233, 128, 128, 128, 20, 95, 153, 243, 164, 173, 255, 203, 128, 128, 128, 1, 222, 248,
   255, 216, 213, 128, 128, 128, 128, 128, 168, 175, 246, 252, 235, 205, 255, 255, 128, 128, 128, 47, 116, 215, 255, 211,
   212, 255, 255, 128, 128, 128, 1, 121, 236, 253, 212, 214, 255, 255, 128, 128, 128, 141, 84, 213, 252, 201, 202, 255,
   219, 128, 128, 128, 42, 80, 160, 240, 162, 185, 255, 205, 128, 128, 128, 1, 1, 255, 128, 128, 128, 128, 128, 128,
   128, 128, 244, 1, 255, 128, 128, 128, 128, 128, 128, 128, 128, 238, 1, 255, 128, 128, 128, 128, 128, 128, 128, 128
]
def _dc_qlookup = [
   4, 5, 6, 7, 8, 9, 10, 10, 11, 12, 13, 14, 15, 16, 17, 17, 18, 19, 20, 20, 21, 21, 22, 22,
   23, 23, 24, 25, 25, 26, 27, 28, 29, 30, 31, 32, 33, 34, 35, 36, 37, 37, 38, 39, 40, 41, 42, 43,
   44, 45, 46, 46, 47, 48, 49, 50, 51, 52, 53, 54, 55, 56, 57, 58, 59, 60, 61, 62, 63, 64, 65, 66,
   67, 68, 69, 70, 71, 72, 73, 74, 75, 76, 76, 77, 78, 79, 80, 81, 82, 83, 84, 85, 86, 87, 88, 89,
   91, 93, 95, 96, 98, 100, 101, 102, 104, 106, 108, 110, 112, 114, 116, 118, 122, 124, 126, 128, 130, 132, 134, 136,
   138, 140, 143, 145, 148, 151, 154, 157
]
def _ac_qlookup = [
   4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27,
   28, 29, 30, 31, 32, 33, 34, 35, 36, 37, 38, 39, 40, 41, 42, 43, 44, 45, 46, 47, 48, 49, 50, 51,
   52, 53, 54, 55, 56, 57, 58, 60, 62, 64, 66, 68, 70, 72, 74, 76, 78, 80, 82, 84, 86, 88, 90, 92,
   94, 96, 98, 100, 102, 104, 106, 108, 110, 112, 114, 116, 119, 122, 125, 128, 131, 134, 137, 140, 143, 146, 149, 152,
   155, 158, 161, 164, 167, 170, 173, 177, 181, 185, 189, 193, 197, 201, 205, 209, 213, 217, 221, 225, 229, 234, 239, 245,
   249, 254, 259, 264, 269, 274, 279, 284
]

def _bands = [0,1,2,3,6,4,5,6,6,6,6,6,6,6,6,7]
def _zig = [0,1,4,8,5,2,3,6,9,12,13,10,7,11,14,15]
def _tree = [-11,2,0,4,-1,6,8,12,-2,10,-3,-4,14,16,-5,-6,18,20,-7,-8,-9,-10]
def _btree = [0,2,-1,4,-2,6,8,12,-3,10,-5,-6,-4,14,-7,16,-8,-9]
def _segment_tree = [2,4,0,-1,-2,-3]
def _ytree = [-4,2,4,6,0,-1,-2,-3]
def _utree = [0,2,-1,4,-2,-3]
def _yp = [145,156,163,128]
def _up = [142,114,183]
def _catbase = [5,7,11,19,35,67]
def _cats = [[159],[165,145],[173,148,140],[176,155,140,135],[180,157,141,134,130],[254,254,243,230,196,177,153,140,133,130,129]]

@inline
fn _ig(int p, int i) int { load64_i(p, i * 8) }

@inline
fn _is(int p, int i, int v) { store64_i(p, v, i * 8) }

mut any _VP8_TREE_B = 0
mut any _VP8_BTREE_B = 0
mut any _VP8_SEGTREE_B = 0
mut any _VP8_YTREE_B = 0
mut any _VP8_UTREE_B = 0
mut any _VP8_BANDS_B = 0
mut any _VP8_ZIG_B = 0
mut any _VP8_YP_B = 0
mut any _VP8_UP_B = 0
mut any _VP8_CATBASE_B = 0
mut any _VP8_KFB_B = 0
mut any _VP8_CAT_OFF_B = 0
mut any _VP8_CAT_LEN_B = 0
mut any _VP8_CAT_PROB_B = 0
mut any _VP8_DCQ_B = 0
mut any _VP8_ACQ_B = 0
mut any _VP8_DEF_PROBS_B = 0
mut any _VP8_FDCT_B = 0
mut any _VP8_WHT_B = 0
mut any _VP8_TOK_BITS_B = 0
mut any _VP8_TOK_OFF_B = 0
mut any _VP8_TOK_LEN_B = 0
mut any _VP8_TOK_NODES_B = 0

fn _vp8_copy_list(list src) any {
   def b = i64buf_new(src.len)
   if !b { return 0 }
   mut int i = 0
   while i < src.len {
      def int v = src.get(i)
      i64buf_store(b, i, v)
      i += 1
   }
   b
}

fn _vp8_ensure_tables() bool {
   if _VP8_TREE_B != 0 { return true }
   def t1 = _vp8_copy_list(_tree)
   def t2 = _vp8_copy_list(_btree)
   def t3 = _vp8_copy_list(_segment_tree)
   def t4 = _vp8_copy_list(_ytree)
   def t5 = _vp8_copy_list(_utree)
   def t6 = _vp8_copy_list(_bands)
   def t7 = _vp8_copy_list(_zig)
   def t8 = _vp8_copy_list(_yp)
   def t9 = _vp8_copy_list(_up)
   def t10 = _vp8_copy_list(_catbase)
   def t11 = _vp8_copy_list(_kf_bmode_prob)
   def t12 = _vp8_copy_list(_dc_qlookup)
   def t13 = _vp8_copy_list(_ac_qlookup)
   def t14 = _vp8_copy_list(_default_coeff_probs)
   def t15 = _vp8_copy_list(_fdct_matrix)
   def t16 = _vp8_copy_list(_wht_matrix)
   def t17 = _vp8_copy_list(_token_bits)
   def co = i64buf_new(6)
   def cl = i64buf_new(6)
   def cp = i64buf_new(32)
   def to = i64buf_new(12)
   def tl = i64buf_new(12)
   def tn = i64buf_new(96)
   if !t1 || !t2 || !t3 || !t4 || !t5 || !t6 || !t7 || !t8 || !t9 || !t10 || !t11 || !t12 || !t13 || !t14 || !t15 || !t16 || !t17 || !co || !cl || !cp || !to || !tl || !tn { return false }
   mut int off = 0
   mut int ci = 0
   while ci < 6 {
      def list ps = _cats[ci]
      i64buf_store(co, ci, off)
      def int plen = ps.len
      i64buf_store(cl, ci, plen)
      mut int j = 0
      while j < plen {
         def int pv = ps.get(j)
         i64buf_store(cp, off + j, pv)
         j += 1
      }
      off += plen
      ci += 1
   }
   off = 0
   ci = 0
   while ci < 12 {
      def list ns = _token_nodes[ci]
      i64buf_store(to, ci, off)
      def int nlen = ns.len
      i64buf_store(tl, ci, nlen)
      mut int j = 0
      while j < nlen {
         def int nv = ns.get(j)
         i64buf_store(tn, off + j, nv)
         j += 1
      }
      off += nlen
      ci += 1
   }
   _VP8_TREE_B = t1
   _VP8_BTREE_B = t2
   _VP8_SEGTREE_B = t3
   _VP8_YTREE_B = t4
   _VP8_UTREE_B = t5
   _VP8_BANDS_B = t6
   _VP8_ZIG_B = t7
   _VP8_YP_B = t8
   _VP8_UP_B = t9
   _VP8_CATBASE_B = t10
   _VP8_KFB_B = t11
   _VP8_DCQ_B = t12
   _VP8_ACQ_B = t13
   _VP8_DEF_PROBS_B = t14
   _VP8_FDCT_B = t15
   _VP8_WHT_B = t16
   _VP8_TOK_BITS_B = t17
   _VP8_CAT_OFF_B = co
   _VP8_CAT_LEN_B = cl
   _VP8_CAT_PROB_B = cp
   _VP8_TOK_OFF_B = to
   _VP8_TOK_LEN_B = tl
   _VP8_TOK_NODES_B = tn
   true
}

;; Reader state in i64buf(6): 0=range, 1=value, 2=pos, 3=end, 4=count, 5=err.
fn _reader_init(int dp, int b, int start, int end) {
   if start + 2 > end {
      _is(b, 0, 255) _is(b, 1, 0) _is(b, 2, end) _is(b, 3, end) _is(b, 4, 0) _is(b, 5, 1)
      return
   }
   _is(b, 0, 255)
   _is(b, 1, (load8(dp, start) << 8) | load8(dp, start + 1))
   _is(b, 2, start + 2)
   _is(b, 3, end)
   _is(b, 4, 0)
   _is(b, 5, 0)
}

fn _bit(int dp, int b, int p) int {
   def int r0 = _ig(b, 0)
   def int split = 1 + (((r0 - 1) * p) >> 8)
   mut int r = split
   mut int v = _ig(b, 1)
   mut int result = 0
   if v >= (split << 8) {
      result = 1
      r = r0 - split
      v = v - (split << 8)
   }
   mut int count = _ig(b, 4)
   mut int pos = _ig(b, 2)
   def int end = _ig(b, 3)
   while r < 128 {
      r = r << 1
      v = v << 1
      count += 1
      if count == 8 {
         count = 0
         if pos < end { v = v | load8(dp, pos) }
         ;; A bounded zero tail is needed to finish VP8 boolean decoding at
         ;; partition EOF; reject a stream that consumes beyond that padding.
         elif pos >= end + 8 { _is(b, 5, 1) }
         pos += 1
      }
   }
   _is(b, 0, r)
   _is(b, 1, v)
   _is(b, 2, pos)
   _is(b, 4, count)
   result
}

fn _uint(int dp, int b, int n) int {
   mut int v = 0
   mut int i = 0
   while i < n {
      v = (v << 1) | _bit(dp, b, 128)
      i += 1
   }
   v
}

fn _signed(int dp, int b, int n) int {
   if _bit(dp, b, 128) == 0 { return 0 }
   def int v = _uint(dp, b, n)
   if _bit(dp, b, 128) != 0 { return -v }
   v
}

fn _read_tree_i(int dp, int b, int tree, int probs_i, int base, int start) int {
   mut int i = start
   while true {
      i = _ig(tree, i + _bit(dp, b, _ig(probs_i, base + (i >> 1))))
      if i <= 0 { return -i }
   }
   0
}

fn _read_tree_u8(int dp, int b, int tree, int probs_u8, int base, int start) int {
   mut int i = start
   while true {
      i = _ig(tree, i + _bit(dp, b, load8(probs_u8, base + (i >> 1))))
      if i <= 0 { return -i }
   }
   0
}

fn _vp8_clip(int v,int hi) int {
   if v < 0 { return 0 }
   if v > hi { return hi }
   v
}
fn _zeros(int n) list {
   mut a = []
   mut i = 0
   while i < n { a = a.append(0) i += 1 }
   a
}

fn _coeff(int dp, int b, int probs_u8, int plane, int ctx, int start, int dc, int ac, int c, int tree, int bands, int zig, int catbase, int cat_off, int cat_len, int cat_prob) int {
   mut int zi = 0
   while zi < 16 { _is(c, zi, 0) zi += 1 }
   mut int nz = 0
   mut int i = start
   mut int prevzero = 0
   while i < 16 {
      def int base = ((plane * 8 + _ig(bands, i)) * 3 + ctx) * 11
      def int tok = _read_tree_u8(dp, b, tree, probs_u8, base, prevzero * 2)
      if tok == 11 { break }
      mut int v = tok
      if tok >= 5 {
         def int cat = tok - 5
         def int coff = _ig(cat_off, cat)
         def int clen = _ig(cat_len, cat)
         mut int j = 0
         v = 0
         while j < clen {
            v = (v << 1) | _bit(dp, b, _ig(cat_prob, coff + j))
            j += 1
         }
         v += _ig(catbase, cat)
      }
      prevzero = 0
      if v == 0 { ctx = 0 prevzero = 1 }
      else {
         ctx = 2
         if v == 1 { ctx = 1 }
         if _bit(dp, b, 128) != 0 { v = -v }
         if i == 0 { v *= dc } else { v *= ac }
         _is(c, _ig(zig, i), v)
         if v != 0 { nz = 1 }
      }
      i += 1
   }
   nz
}

fn _idct_into(int c, int t, int o) {
   mut int i = 0
   while i < 4 {
      def int c0 = _ig(c, i)
      def int c4 = _ig(c, i + 4)
      def int c8 = _ig(c, i + 8)
      def int c12 = _ig(c, i + 12)
      def int a = c0 + c8
      def int b = c0 - c8
      def int cc = ((c4 * 35468) >> 16) - c12 - ((c12 * 20091) >> 16)
      def int d = c4 + ((c4 * 20091) >> 16) + ((c12 * 35468) >> 16)
      _is(t, i, a + d)
      _is(t, i + 4, b + cc)
      _is(t, i + 8, b - cc)
      _is(t, i + 12, a - d)
      i += 1
   }
   i = 0
   while i < 16 {
      def int t0 = _ig(t, i)
      def int t1 = _ig(t, i + 1)
      def int t2 = _ig(t, i + 2)
      def int t3 = _ig(t, i + 3)
      def int a = t0 + t2
      def int b = t0 - t2
      def int cc = ((t1 * 35468) >> 16) - t3 - ((t3 * 20091) >> 16)
      def int d = t1 + ((t1 * 20091) >> 16) + ((t3 * 35468) >> 16)
      _is(o, i, (a + d + 4) >> 3)
      _is(o, i + 1, (b + cc + 4) >> 3)
      _is(o, i + 2, (b - cc + 4) >> 3)
      _is(o, i + 3, (a - d + 4) >> 3)
      i += 4
   }
}

;; Inverse 4x4 Walsh-Hadamard transform for the optional Y2 DC coefficients.
fn _iwht_into(int c, int t, int o) {
   mut int x = 0
   while x < 4 {
      def int c0 = _ig(c, x)
      def int c4 = _ig(c, 4 + x)
      def int c8 = _ig(c, 8 + x)
      def int c12 = _ig(c, 12 + x)
      def int a = c0 + c12
      def int b = c4 + c8
      def int cc = c4 - c8
      def int d = c0 - c12
      _is(t, x, a + b)
      _is(t, 4 + x, cc + d)
      _is(t, 8 + x, a - b)
      _is(t, 12 + x, d - cc)
      x += 1
   }
   mut int y = 0
   while y < 4 {
      def int i = y * 4
      def int t0 = _ig(t, i)
      def int t1 = _ig(t, i + 1)
      def int t2 = _ig(t, i + 2)
      def int t3 = _ig(t, i + 3)
      def int a = t0 + t3
      def int b = t1 + t2
      def int cc = t1 - t2
      def int d = t0 - t3
      _is(o, i, (a + b + 3) >> 3)
      _is(o, i + 1, (cc + d + 3) >> 3)
      _is(o, i + 2, (a - b + 3) >> 3)
      _is(o, i + 3, (d - cc + 3) >> 3)
      y += 1
   }
}

fn _predict(int p,int stride,int x,int y,int n,int mode,bool small) bool {
   mut int sum = 0
   mut int i = 0
   while i < n {
      if y > 0 { sum += load8(p, (y-1)*stride+x+i) }
      elif small { sum += 127 }
      if x > 0 { sum += load8(p, (y+i)*stride+x-1) }
      elif small { sum += 129 }
      i += 1
   }
   mut int dc = 128
   if small || (x>0 && y>0) { dc = (sum+n)/(2*n) }
   elif x>0 || y>0 { dc = (sum+(n>>1))/n }
   mut int corner = 127
   if y>0 {
      corner = 129
      if x>0 { corner = load8(p, (y-1)*stride+x-1) }
   }
   if mode > 3 { return false }
   mut int j = 0
   while j < n {
      def int row_off = (y+j)*stride + x
      def int b_val = x > 0 ? load8(p, row_off - 1) : 129
      mut int k = 0
      while k < n {
         mut int v = dc
         if mode == 1 {
            def int a_val = y > 0 ? load8(p, (y-1)*stride+x+k) : 127
            v = _vp8_clip(a_val + b_val - corner, 255)
         } elif mode == 2 {
            v = y > 0 ? load8(p, (y-1)*stride+x+k) : 127
         } elif mode == 3 {
            v = b_val
         }
         store8(p, v, row_off + k)
         k += 1
      }
      j += 1
   }
   true
}

fn _add(int p,int stride,int x,int y,int c,int t,int o) {
   _idct_into(c, t, o)
   mut int i = 0
   while i < 16 {
      def int j = (y+(i>>2))*stride+x+(i&3)
      store8(p, _vp8_clip(load8(p, j) + _ig(o, i), 255), j)
      i += 1
   }
}

fn _abs(int v) int {
   if v<0 { return -v }
   v
}
fn _sat8(int v) int { _vp8_clip(v+128,255)-128 }
;; VP8 deblocking after the full frame has been reconstructed (RFC 6386,
;; section 15). `at` is the first pixel on the far side of the block edge.
fn _filter_segment(int pixels,int at,int step,int edge,int interior,int hev,bool simple,bool mb) {
   def int p0=load8(pixels, at-step)
   def int p1=load8(pixels, at-2*step)
   def int q0=load8(pixels, at)
   def int q1=load8(pixels, at+step)
   if 2*_abs(p0-q0)+(_abs(p1-q1)>>1)>edge { return }
   if !simple {
      def int p2=load8(pixels, at-3*step)
      def int p3=load8(pixels, at-4*step)
      def int q2=load8(pixels, at+2*step)
      def int q3=load8(pixels, at+3*step)
      if _abs(p3-p2)>interior || _abs(p2-p1)>interior || _abs(p1-p0)>interior ||
         _abs(q3-q2)>interior || _abs(q2-q1)>interior || _abs(q1-q0)>interior { return }
      if _abs(p1-p0)<=hev && _abs(q1-q0)<=hev && mb {
         def int a=_sat8(_sat8(p1-q1)+3*(q0-p0))
         def int d0=(27*a+63)>>7
         def int d1=(18*a+63)>>7
         def int d2=(9*a+63)>>7
         store8(pixels, _vp8_clip(p0+d0,255), at-step)
         store8(pixels, _vp8_clip(q0-d0,255), at)
         store8(pixels, _vp8_clip(p1+d1,255), at-2*step)
         store8(pixels, _vp8_clip(q1-d1,255), at+step)
         store8(pixels, _vp8_clip(p2+d2,255), at-3*step)
         store8(pixels, _vp8_clip(q2-d2,255), at+2*step)
         return
      }
   }
   mut outer=true
   if !simple && _abs(p1-p0)<=hev && _abs(q1-q0)<=hev { outer=false }
   mut int a=3*(q0-p0)
   if outer { a+=_sat8(p1-q1) }
   a=_sat8(a)
   def int f0=_sat8(a+4)>>3
   def int f1=_sat8(a+3)>>3
   store8(pixels, _vp8_clip(p0+f1,255), at-step)
   store8(pixels, _vp8_clip(q0-f0,255), at)
   if !outer {
      def int d=(f0+1)>>1
      store8(pixels, _vp8_clip(p1+d,255), at-2*step)
      store8(pixels, _vp8_clip(q1-d,255), at+step)
   }
}

;; Block geometry and filter ordering are shared by the luma and the two
;; chroma planes. Skip inner edges for undistorted 16x16 prediction blocks.
fn _filter_frame_plane(int pixels,int stride,int mbw,int mbh,int block,int levels,int sharp,bool simple,int inner) {
   mut int my=0
   while my<mbh {
      mut int mx=0
      while mx<mbw {
         def int mbid=my*mbw+mx
         def int level=load8(levels, mbid)
         if level>0 {
            mut int interior=level
            if sharp>0 {
               if sharp>4 { interior=interior>>2 } else { interior=interior>>1 }
               if interior>9-sharp { interior=9-sharp }
            }
            if interior<1 { interior=1 }
            def int edge=level*2+interior
            mut int hev=0
            if level>=15 { hev=1 }
            if level>=40 { hev=2 }
            def int at=(my*block)*stride+mx*block
            def int has_inner=load8(inner, mbid)
            if mx>0 {
               mut int j=0
               while j<block {
                  _filter_segment(pixels,at+j*stride,1,edge+4,interior,hev,simple,true)
                  j+=1
               }
            }
            if has_inner != 0 {
               mut int sub=4
               while sub<block {
                  mut int j=0
                  while j<block {
                     _filter_segment(pixels,at+j*stride+sub,1,edge,interior,hev,simple,false)
                     j+=1
                  }
                  sub+=4
               }
            }
            if my>0 {
               mut int j=0
               while j<block {
                  _filter_segment(pixels,at+j,stride,edge+4,interior,hev,simple,true)
                  j+=1
               }
            }
            if has_inner != 0 {
               mut int sub=4
               while sub<block {
                  mut int j=0
                  while j<block {
                     _filter_segment(pixels,at+sub*stride+j,stride,edge,interior,hev,simple,false)
                     j+=1
                  }
                  sub+=4
               }
            }
         }
         mx+=1
      }
      my+=1
   }
}

;; Chroma samples are centered between luma pixels. Replicate visible
;; edges, then use a separable 3:1 interpolation with one rounding step.
fn _chroma(int p,int stride,int w,int h,int x,int y) int {
   def int cx=x>>1
   def int cy=y>>1
   mut int nx=cx-1
   mut int ny=cy-1
   if (x&1) != 0 { nx=cx+1 }
   if (y&1) != 0 { ny=cy+1 }
   nx=_vp8_clip(nx,(w-1)>>1)
   ny=_vp8_clip(ny,(h-1)>>1)
   def int a=load8(p, cy*stride+cx)
   def int b=load8(p, cy*stride+nx)
   def int c=load8(p, ny*stride+cx)
   def int d=load8(p, ny*stride+nx)
   (9*a+3*b+3*c+d+8)>>4
}

fn _avg2(int a,int b) int { (a+b+1)>>1 }
fn _avg3(int a,int b,int c) int { (a+2*b+c+2)>>2 }

;; Predict the ten intra 4x4 VP8 luma modes using the previously reconstructed
;; pixels of this frame. For the right-edge subblocks of a macroblock, the
;; extra top-right predictors come from the row above that macroblock.
;; Scratch `sc` is a reused i64buf(48): a[0..7], l[8..11], e[12..20], b[24..39].
fn _predict4(int p,int stride,int mbwidth,int x,int y,int mode,int sc) bool {
   if mode<0 || mode>9 { return false }
   mut int corner=127
   if y>0 && x>0 { corner=load8(p, (y-1)*stride+x-1) }
   elif y>0 { corner=129 }
   mut int k=0
   while k<8 {
      mut int v=127
      if y>0 {
         mut int xx=x+k
         mut int yy=y-1
         if (x&15)==12 && k>=4 {
            yy=(y&-16)-1
            if xx>=mbwidth*16 { xx=mbwidth*16-1 }
         }
         if yy>=0 {
            if xx>=stride { xx=stride-1 }
            v=load8(p, yy*stride+xx)
         }
      }
      _is(sc, k, v)
      k+=1
   }
   k=0
   while k<4 {
      def int lv = x>0 ? load8(p, (y+k)*stride+x-1) : 129
      _is(sc, 8 + k, lv)
      k+=1
   }
   def int a0=_ig(sc,0) def int a1=_ig(sc,1) def int a2=_ig(sc,2) def int a3=_ig(sc,3)
   def int a4=_ig(sc,4) def int a5=_ig(sc,5) def int a6=_ig(sc,6) def int a7=_ig(sc,7)
   def int l0=_ig(sc,8) def int l1=_ig(sc,9) def int l2=_ig(sc,10) def int l3=_ig(sc,11)
   _is(sc, 12, l3) _is(sc, 13, l2) _is(sc, 14, l1) _is(sc, 15, l0)
   _is(sc, 16, corner)
   _is(sc, 17, a0) _is(sc, 18, a1) _is(sc, 19, a2) _is(sc, 20, a3)
   if mode==0 {
      def int total = (4 + a0 + a1 + a2 + a3 + l0 + l1 + l2 + l3) >> 3
      k=0
      while k<16 { _is(sc, 24+k, total) k+=1 }
   } elif mode==1 {
      mut int row=0
      while row<4 {
         def int lr = _ig(sc, 8 + row)
         mut int col=0
         while col<4 {
            _is(sc, 24 + row*4 + col, _vp8_clip(lr + _ig(sc, col) - corner, 255))
            col+=1
         }
         row+=1
      }
   } elif mode==2 {
      k=0
      while k<4 {
         def int v=_avg3(k==0?corner:_ig(sc, k-1), _ig(sc, k), _ig(sc, k+1))
         _is(sc, 24+k, v) _is(sc, 28+k, v) _is(sc, 32+k, v) _is(sc, 36+k, v)
         k+=1
      }
   } elif mode==3 {
      k=0
      while k<4 {
         def int v=_avg3(k==0?corner:_ig(sc, 8+k-1), _ig(sc, 8+k), _ig(sc, 8+(k==3?3:k+1)))
         _is(sc, 24+k*4, v) _is(sc, 25+k*4, v) _is(sc, 26+k*4, v) _is(sc, 27+k*4, v)
         k+=1
      }
   } elif mode==4 {
      mut int row=0
      while row<4 {
         mut int col=0
         while col<4 {
            def int d=row+col+1
            def int v = d==7 ? _avg3(a6, a7, a7) : _avg3(_ig(sc, d-1), _ig(sc, d), _ig(sc, d+1))
            _is(sc, 24+row*4+col, v)
            col+=1
         }
         row+=1
      }
   } elif mode==5 {
      mut int row=0
      while row<4 {
         mut int col=0
         while col<4 {
            def int d=4-row+col
            _is(sc, 24+row*4+col, _avg3(_ig(sc, 12+d-1), _ig(sc, 12+d), _ig(sc, 12+d+1)))
            col+=1
         }
         row+=1
      }
   } elif mode==6 {
      def int e1=_ig(sc,13) def int e2=_ig(sc,14) def int e3=_ig(sc,15) def int e4=_ig(sc,16)
      def int e5=_ig(sc,17) def int e6=_ig(sc,18) def int e7=_ig(sc,19) def int e8=_ig(sc,20)
      def int v13=_avg3(e3,e4,e5) def int v9=_avg2(e4,e5) def int v14=_avg3(e4,e5,e6)
      def int v10=_avg2(e5,e6) def int v15=_avg3(e5,e6,e7) def int v11=_avg2(e6,e7)
      _is(sc, 36, _avg3(e1,e2,e3)) _is(sc, 32, _avg3(e2,e3,e4))
      _is(sc, 37, v13) _is(sc, 28, v13)
      _is(sc, 33, v9) _is(sc, 24, v9)
      _is(sc, 38, v14) _is(sc, 29, v14)
      _is(sc, 34, v10) _is(sc, 25, v10)
      _is(sc, 39, v15) _is(sc, 30, v15)
      _is(sc, 35, v11) _is(sc, 26, v11)
      _is(sc, 31, _avg3(e6,e7,e8)) _is(sc, 27, _avg2(e7,e8))
   } elif mode==7 {
      def int v8=_avg2(a1,a2) def int v5=_avg3(a1,a2,a3) def int v9=_avg2(a2,a3)
      def int v13=_avg3(a2,a3,a4) def int v10=_avg2(a3,a4) def int v14=_avg3(a3,a4,a5)
      _is(sc, 24, _avg2(a0,a1)) _is(sc, 28, _avg3(a0,a1,a2))
      _is(sc, 32, v8) _is(sc, 25, v8)
      _is(sc, 29, v5) _is(sc, 36, v5)
      _is(sc, 33, v9) _is(sc, 26, v9)
      _is(sc, 37, v13) _is(sc, 30, v13)
      _is(sc, 34, v10) _is(sc, 27, v10)
      _is(sc, 38, v14) _is(sc, 31, v14)
      _is(sc, 35, _avg3(a4,a5,a6)) _is(sc, 39, _avg3(a5,a6,a7))
   } elif mode==8 {
      def int e0=_ig(sc,12) def int e1=_ig(sc,13) def int e2=_ig(sc,14) def int e3=_ig(sc,15)
      def int e4=_ig(sc,16) def int e5=_ig(sc,17) def int e6=_ig(sc,18) def int e7=_ig(sc,19)
      def int v8=_avg2(e1,e2) def int v9=_avg3(e1,e2,e3) def int v10=_avg2(e2,e3)
      def int v11=_avg3(e2,e3,e4) def int v6=_avg2(e3,e4) def int v7=_avg3(e3,e4,e5)
      _is(sc, 36, _avg2(e0,e1)) _is(sc, 37, _avg3(e0,e1,e2))
      _is(sc, 32, v8) _is(sc, 38, v8)
      _is(sc, 33, v9) _is(sc, 39, v9)
      _is(sc, 34, v10) _is(sc, 28, v10)
      _is(sc, 35, v11) _is(sc, 29, v11)
      _is(sc, 30, v6) _is(sc, 24, v6)
      _is(sc, 31, v7) _is(sc, 25, v7)
      _is(sc, 26, _avg3(e4,e5,e6)) _is(sc, 27, _avg3(e5,e6,e7))
   } else {
      def int v2=_avg2(l1,l2) def int v3=_avg3(l1,l2,l3) def int v6=_avg2(l2,l3) def int v7=_avg3(l2,l3,l3)
      _is(sc, 24, _avg2(l0,l1)) _is(sc, 25, _avg3(l0,l1,l2))
      _is(sc, 26, v2) _is(sc, 28, v2)
      _is(sc, 27, v3) _is(sc, 29, v3)
      _is(sc, 30, v6) _is(sc, 32, v6)
      _is(sc, 31, v7) _is(sc, 33, v7)
      k=10
      while k<16 { _is(sc, 24+k, l3) k+=1 }
   }
   k=0
   while k<16 {
      store8(p, _ig(sc, 24+k), (y+(k>>2))*stride+x+(k&3))
      k+=1
   }
   true
}

;; Reconstruct a keyframe across multiple macroblocks. The mode partition is
;; shared by all macroblocks; coefficient partitions alternate by MB row.
fn _decode_multi(str data,int offset,int size,int w,int h,int tag) any {
   if !_vp8_ensure_tables() { return 0 }
   def int dp = int(ptr_add(data, 0))
   def int tree_b = int(_VP8_TREE_B)
   def int btree_b = int(_VP8_BTREE_B)
   def int segtree_b = int(_VP8_SEGTREE_B)
   def int ytree_b = int(_VP8_YTREE_B)
   def int utree_b = int(_VP8_UTREE_B)
   def int bands_b = int(_VP8_BANDS_B)
   def int zig_b = int(_VP8_ZIG_B)
   def int yp_b = int(_VP8_YP_B)
   def int up_b = int(_VP8_UP_B)
   def int catbase_b = int(_VP8_CATBASE_B)
   def int kfb_b = int(_VP8_KFB_B)
   def int cat_off_b = int(_VP8_CAT_OFF_B)
   def int cat_len_b = int(_VP8_CAT_LEN_B)
   def int cat_prob_b = int(_VP8_CAT_PROB_B)
   def int dcq_b = int(_VP8_DCQ_B)
   def int acq_b = int(_VP8_ACQ_B)
   def end=offset+size
   def tokenpos=offset+10+(tag>>5)
   if tokenpos<offset+12 || tokenpos+2>end { return 0 }
   def b_buf = i64buf_new(6)
   def seg_q_buf = i64buf_new(4)
   def seg_f_buf = i64buf_new(4)
   def seg_p_buf = i64buf_new(4)
   def ref_d_buf = i64buf_new(4)
   def mode_d_buf = i64buf_new(4)
   def probs_buf = zalloc(1056)
   defer { if probs_buf { free(probs_buf) } }
   if !b_buf || !seg_q_buf || !seg_f_buf || !seg_p_buf || !ref_d_buf || !mode_d_buf || !probs_buf { return 0 }
   def int b = int(b_buf)
   def int segment_quant = int(seg_q_buf)
   def int segment_filter = int(seg_f_buf)
   def int segment_prob = int(seg_p_buf)
   def int ref_deltas = int(ref_d_buf)
   def int mode_deltas = int(mode_d_buf)
   def int probs = int(probs_buf)
   mut int zi0 = 0
   while zi0 < 4 {
      _is(segment_quant, zi0, 0) _is(segment_filter, zi0, 0)
      _is(segment_prob, zi0, 255) _is(ref_deltas, zi0, 0) _is(mode_deltas, zi0, 0)
      zi0 += 1
   }
   _reader_init(dp, b, offset+10, tokenpos)
   if _bit(dp,b,128) != 0 || _bit(dp,b,128) != 0 { return 0 }
   def segmentation=_bit(dp,b,128)
   mut int update_map=0
   mut int absolute=0
   if segmentation != 0 {
      update_map=_bit(dp,b,128)
      if _bit(dp,b,128) != 0 {
         absolute=_bit(dp,b,128)
         mut i=0
         while i<4 { _is(segment_quant, i, _signed(dp,b,7)) i+=1 }
         i=0
         while i<4 { _is(segment_filter, i, _signed(dp,b,6)) i+=1 }
      }
      if update_map != 0 {
         mut i=0
         while i<3 {
            if _bit(dp,b,128) != 0 { _is(segment_prob, i, _uint(dp,b,8)) }
            i+=1
         }
      }
   }
   def simple=_bit(dp,b,128)
   def filter=_uint(dp,b,6)
   def sharp=_uint(dp,b,3)
   def loop_filter_delta=_bit(dp,b,128)
   if loop_filter_delta != 0 && _bit(dp,b,128) != 0 {
      mut i=0
      while i<4 { _is(ref_deltas, i, _signed(dp,b,6)) i+=1 }
      i=0
      while i<4 { _is(mode_deltas, i, _signed(dp,b,6)) i+=1 }
   }
   def n_parts=1<<_uint(dp,b,2)
   def q=_uint(dp,b,7)
   def yd=_signed(dp,b,4)
   def y2d=_signed(dp,b,4)
   def y2a=_signed(dp,b,4)
   def uvd=_signed(dp,b,4)
   def uva=_signed(dp,b,4)
   _bit(dp,b,128)  ;; refresh entropy probabilities
   mut i=0
   while i<1056 {
      mut int p=int(_default_coeff_probs[i])
      if _bit(dp,b,int(_coeff_update_probs[i])) != 0 { p=_uint(dp,b,8) }
      store8(probs, p, i)
      i+=1
   }
   def has_skip=_bit(dp,b,128)
   mut skip_prob=0
   if has_skip != 0 { skip_prob=_uint(dp,b,8) }
   if _ig(b, 5) != 0 { return 0 }

   def part_table_end=tokenpos+3*(n_parts-1)
   if part_table_end>end-2 { return 0 }
   def readers_buf = i64buf_new(n_parts)
   if !readers_buf { return 0 }
   mut ptr=part_table_end
   i=0
   while i<n_parts {
      mut part_end=end
      if i<n_parts-1 {
         def pos=tokenpos+3*i
         def len=load8(dp,pos)|(load8(dp,pos+1)<<8)|(load8(dp,pos+2)<<16)
         if len<2 || len>end-ptr { return 0 }
         part_end=ptr+len
      }
      if part_end-ptr<2 { return 0 }
      def rb = i64buf_new(6)
      if !rb { return 0 }
      _reader_init(dp, int(rb), ptr, part_end)
      i64buf_store(readers_buf, i, int(rb))
      ptr=part_end
      i+=1
   }
   def int readers = int(readers_buf)

   def mbw=(w+15)>>4
   def mbh=(h+15)>>4
   if mbw*mbh>65536 { return 0 }
   def stride=mbw*16
   def chroma_stride=mbw*8
   def bw=mbw*4
   def cw=mbw*2
   def y_buf = zalloc(stride*mbh*16)
   def u_buf = zalloc(chroma_stride*mbh*8)
   def v_buf = zalloc(chroma_stride*mbh*8)
   def modes_buf = zalloc(bw*mbh*4)
   def nz_y_buf = zalloc(bw*mbh*4)
   def nz_u_buf = zalloc(cw*mbh*2)
   def nz_v_buf = zalloc(cw*mbh*2)
   def nz_y2_buf = zalloc(mbw*mbh)
   def filter_inner_buf = zalloc(mbw*mbh)
   def filter_levels_buf = zalloc(mbw*mbh)
   defer {
      if y_buf { free(y_buf) }
      if u_buf { free(u_buf) }
      if v_buf { free(v_buf) }
      if modes_buf { free(modes_buf) }
      if nz_y_buf { free(nz_y_buf) }
      if nz_u_buf { free(nz_u_buf) }
      if nz_v_buf { free(nz_v_buf) }
      if nz_y2_buf { free(nz_y2_buf) }
      if filter_inner_buf { free(filter_inner_buf) }
      if filter_levels_buf { free(filter_levels_buf) }
   }
   def sc_bm = i64buf_new(16)
   def sc_y2 = i64buf_new(16)
   def sc_dc = i64buf_new(16)
   def sc_c = i64buf_new(16)
   def sc_t = i64buf_new(16)
   def sc_o = i64buf_new(16)
   def sc_p4 = i64buf_new(48)
   if !y_buf || !u_buf || !v_buf || !modes_buf || !nz_y_buf || !nz_u_buf || !nz_v_buf || !nz_y2_buf || !filter_inner_buf || !filter_levels_buf ||
      !sc_bm || !sc_y2 || !sc_dc || !sc_c || !sc_t || !sc_o || !sc_p4 { return 0 }
   def int y = int(y_buf)
   def int u = int(u_buf)
   def int v = int(v_buf)
   def int modes = int(modes_buf)
   def int nz_y = int(nz_y_buf)
   def int nz_u = int(nz_u_buf)
   def int nz_v = int(nz_v_buf)
   def int nz_y2 = int(nz_y2_buf)
   def int filter_inner = int(filter_inner_buf)
   def int filter_levels = int(filter_levels_buf)
   def int bm = int(sc_bm)
   def int y2 = int(sc_y2)
   def int dc_blocks = int(sc_dc)
   def int c = int(sc_c)
   def int st = int(sc_t)
   def int so = int(sc_o)
   def int p4sc = int(sc_p4)
   mut my=0
   while my<mbh {
      def int t = _ig(readers, my % n_parts)
      mut mx=0
      while mx<mbw {
         mut segment=0
         if segmentation != 0 && update_map != 0 {
            segment=_read_tree_i(dp,b,segtree_b,segment_prob,0,0)
         }
         if segment<0 || segment>3 { return 0 }
         mut q_mb=q
         mut lf_mb=filter
         if segmentation != 0 {
            if absolute != 0 {
               q_mb=_ig(segment_quant, segment)
               lf_mb=_ig(segment_filter, segment)
            } else {
               q_mb+=_ig(segment_quant, segment)
               lf_mb+=_ig(segment_filter, segment)
            }
         }
         q_mb=_vp8_clip(q_mb,127)
         def dc_y=_ig(dcq_b, _vp8_clip(q_mb+yd,127))
         def ac_y=_ig(acq_b, q_mb)
         def dc_y2=_ig(dcq_b, _vp8_clip(q_mb+y2d,127))*2
         mut ac_y2=_ig(acq_b, _vp8_clip(q_mb+y2a,127))*155/100
         if ac_y2<8 { ac_y2=8 }
         mut dc_uv=_ig(dcq_b, _vp8_clip(q_mb+uvd,127))
         if dc_uv>132 { dc_uv=132 }
         def ac_uv=_ig(acq_b, _vp8_clip(q_mb+uva,127))
         mut skip=0
         if has_skip != 0 { skip=_bit(dp,b,skip_prob) }
         def ym=_read_tree_i(dp,b,ytree_b,yp_b,0,0)
         if loop_filter_delta != 0 {
            lf_mb+=_ig(ref_deltas, 0)
            if ym==4 { lf_mb+=_ig(mode_deltas, 0) }
         }
         def y2id=my*mbw+mx
         store8(filter_levels, _vp8_clip(lf_mb,63), y2id)
         if ym==4 {
            i=0
            while i<16 {
               def xx=mx*4+(i&3)
               def yy=my*4+(i>>2)
               def at=yy*bw+xx
               mut int a=0
               mut int l=0
               if yy>0 { a=load8(modes, at-bw) }
               if xx>0 { l=load8(modes, at-1) }
               def int mode=_read_tree_i(dp,b,btree_b,kfb_b,(a*10+l)*9,0)
               if mode<0 || mode>9 { return 0 }
               _is(bm, i, mode)
               store8(modes, mode, at)
               i+=1
            }
         } else {
            if ym<0 || ym>3 { return 0 }
            mut int mode=0
            if ym==1 { mode=2 }
            elif ym==2 { mode=3 }
            elif ym==3 { mode=1 }
            i=0
            while i<16 {
               _is(bm, i, mode)
               store8(modes, mode, (my*4+(i>>2))*bw+mx*4+(i&3))
               i+=1
            }
         }
         def uv=_read_tree_i(dp,b,utree_b,up_b,0,0)
         if uv<0 || uv>3 || _ig(b, 5) != 0 { return 0 }
         mut filter_this=0
         if ym==4 { filter_this=1 }
         def cy2=(mx>0?load8(nz_y2, y2id-1):0)+(my>0?load8(nz_y2, y2id-mbw):0)
         if ym!=4 {
            mut int y2_nz = 0
            if skip == 0 {
               y2_nz = _coeff(dp,t,probs,1,cy2,0,dc_y2,ac_y2,y2,tree_b,bands_b,zig_b,catbase_b,cat_off_b,cat_len_b,cat_prob_b)
            } else {
               mut int zi = 0
               while zi < 16 { _is(y2, zi, 0) zi += 1 }
            }
            store8(nz_y2, y2_nz, y2id)
            if y2_nz != 0 { filter_this=1 }
            _iwht_into(y2, st, dc_blocks)
         }
         if ym!=4 {
            mut prediction=ym
            if ym==1 { prediction=2 }
            elif ym==2 { prediction=3 }
            elif ym==3 { prediction=1 }
            if !_predict(y,stride,mx*16,my*16,16,prediction,false) { return 0 }
         }
         i=0
         while i<16 {
            def xx=mx*4+(i&3)
            def yy=my*4+(i>>2)
            def at=yy*bw+xx
            def ctx=(xx>0?load8(nz_y, at-1):0)+(yy>0?load8(nz_y, at-bw):0)
            mut int c_nz = 0
            if skip == 0 {
               c_nz = _coeff(dp,t,probs,ym==4?3:0,ctx,ym==4?0:1,dc_y,ac_y,c,tree_b,bands_b,zig_b,catbase_b,cat_off_b,cat_len_b,cat_prob_b)
            } else {
               mut int zi = 0
               while zi < 16 { _is(c, zi, 0) zi += 1 }
            }
            store8(nz_y, c_nz, at)
            if c_nz != 0 { filter_this=1 }
            if ym!=4 { _is(c, 0, _ig(dc_blocks, i)) }
            def x=mx*16+(i&3)*4
            def yy_pix=my*16+(i>>2)*4
            if ym==4 && !_predict4(y,stride,mbw,x,yy_pix,_ig(bm, i),p4sc) { return 0 }
            _add(y,stride,x,yy_pix,c,st,so)
            i+=1
         }
         mut uv_prediction=uv
         if uv==1 { uv_prediction=2 }
         elif uv==2 { uv_prediction=3 }
         elif uv==3 { uv_prediction=1 }
         if !_predict(u,chroma_stride,mx*8,my*8,8,uv_prediction,false) || !_predict(v,chroma_stride,mx*8,my*8,8,uv_prediction,false) { return 0 }
         mut plane=0
         while plane<2 {
            def int buf=plane==0?u:v
            def int marks=plane==0?nz_u:nz_v
            mut j=0
            while j<4 {
               def xx=mx*2+(j&1)
               def yy=my*2+(j>>1)
               def at=yy*cw+xx
               def ctx=(xx>0?load8(marks, at-1):0)+(yy>0?load8(marks, at-cw):0)
               mut int c_nz = 0
               if skip == 0 {
                  c_nz = _coeff(dp,t,probs,2,ctx,0,dc_uv,ac_uv,c,tree_b,bands_b,zig_b,catbase_b,cat_off_b,cat_len_b,cat_prob_b)
               } else {
                  mut int zi = 0
                  while zi < 16 { _is(c, zi, 0) zi += 1 }
               }
               store8(marks, c_nz, at)
               if c_nz != 0 { filter_this=1 }
               _add(buf,chroma_stride,mx*8+(j&1)*4,my*8+(j>>1)*4,c,st,so)
               j+=1
            }
            plane+=1
         }
         if _ig(t, 5) != 0 { return 0 }
         store8(filter_inner, filter_this, y2id)
         mx+=1
      }
      my+=1
   }
   if _ig(b, 5) != 0 { return 0 }
   _filter_frame_plane(y,stride,mbw,mbh,16,filter_levels,sharp,bool(simple),filter_inner)
   if !simple {
      _filter_frame_plane(u,chroma_stride,mbw,mbh,8,filter_levels,sharp,false,filter_inner)
      _filter_frame_plane(v,chroma_stride,mbw,mbh,8,filter_levels,sharp,false,filter_inner)
   }
   def raw=malloc(w*h*4+32)
   if !raw { return 0 }
   i=0
   while i<w*h {
      def x=i%w
      def yy=i/w
      def cy=load8(y, yy*stride+x)-16
      def cu=_chroma(u,chroma_stride,w,h,x,yy)-128
      def cv=_chroma(v,chroma_stride,w,h,x,yy)-128
      store8(raw,_vp8_clip((298*cy+409*cv+128)>>8,255),i*4)
      store8(raw,_vp8_clip((298*cy-100*cu-208*cv+128)>>8,255),i*4+1)
      store8(raw,_vp8_clip((298*cy+516*cu+128)>>8,255),i*4+2)
      store8(raw,255,i*4+3)
      i+=1
   }
   {"width":w,"height":h,"channels":4,"data":init_str(raw,w*h*4)}
}

;; Decode a still VP8 keyframe, including segmented quantization and filtering.
fn decode(str data,int offset,int size) any {
   if offset<0 || size<12 || offset>data.len || size>data.len-offset { return 0 }
   def end=offset+size
   def tag=load8(data,offset)|(load8(data,offset+1)<<8)|(load8(data,offset+2)<<16)
   if (tag&1)!=0 || (tag&14)!=0 || (tag&16)==0 { return 0 }
   if load8(data,offset+3)!=157 || load8(data,offset+4)!=1 || load8(data,offset+5)!=42 { return 0 }
   def w=(load8(data,offset+6)|(load8(data,offset+7)<<8))&0x3fff
   def h=(load8(data,offset+8)|(load8(data,offset+9)<<8))&0x3fff
   if w<1 || h<1 || w*h>16777216 { return 0 }
   return _decode_multi(data,offset,size,w,h,tag)
}

;; Alpha subchunk decode for extended lossy WebP (ALPH chunk).
fn _clip8(int v) int {
   if v < 0 { return 0 }
   if v > 255 { return 255 }
   v
}

fn decode_alpha(str data, int offset, int size, int width, int height) any {
   "Returns width*height alpha bytes for an ALPH chunk, or 0 on failure."
   if width < 1 || height < 1 || width > 16384 || height > 16384 || width * height > 16777216 ||
      offset < 0 || size < 2 || offset > data.len || size > data.len - offset { return 0 }
   def flags = load8(data, offset)
   def compression = flags & 3
   def filter = (flags >> 2) & 3
   if compression > 1 || (flags & 0xF0) != 0 { return 0 }
   def count = width * height
   mut any compressed_pixels = 0
   mut stream = 0
   if compression == 0 {
      if size - 1 != count { return 0 }
   } else {
      ;; ALPH stores the VP8L image stream without its usual five-byte
      ;; signature/dimension header. Restore that header using the canvas size.
      def raw = malloc(size + 5 + 32)
      if !raw { return 0 }
      store8(raw, 0x2f, 0)
      def dimensions = (width - 1) | ((height - 1) << 14)
      mut k = 0
      while k < 4 {
         store8(raw, (dimensions >> (8*k)) & 255, k + 1)
         k += 1
      }
      k = 1
      while k < size {
         store8(raw, load8(data, offset + k), k + 4)
         k += 1
      }
      stream = init_str(raw, size + 4)
      if !stream { free(raw) return 0 }
      compressed_pixels = decode_lossless(stream, 0, stream.len)
      free(stream)
      if !is_dict(compressed_pixels) { return 0 }
      if int(compressed_pixels.get("width", 0)) != width ||
         int(compressed_pixels.get("height", 0)) != height {
         def invalid_pixels = compressed_pixels.get("data", 0)
         if is_str(invalid_pixels) { free(invalid_pixels) }
         return 0
      }
   }
   mut any pixels = 0
   if compression == 1 {
      pixels = compressed_pixels.get("data", 0)
      if !is_str(pixels) { return 0 }
      if pixels.len != count * 4 { free(pixels) return 0 }
   }
   def output = malloc(count + 32)
   if !output {
      if compression == 1 && is_str(pixels) { free(pixels) }
      return 0
   }
   mut i = 0
   while i < count {
      mut value = 0
      if compression == 0 { value = load8(data, offset + 1 + i) }
      else { value = load8(pixels, i * 4 + 1) }
      def x = i % width
      def y = i / width
      mut pred = 0
      if filter != 0 {
         if x == 0 && y > 0 { pred = load8(output, i - width) }
         elif y == 0 && x > 0 { pred = load8(output, i - 1) }
         elif x > 0 && y > 0 {
            if filter == 1 { pred = load8(output, i - 1) }
            elif filter == 2 { pred = load8(output, i - width) }
            else {
               pred = _clip8(load8(output, i - 1) + load8(output, i - width) -
                             load8(output, i - width - 1))
            }
         }
      }
      store8(output, (value + pred) & 255, i)
      i += 1
   }
   if compression == 1 { free(pixels) }
   def result = init_str(output, count)
   if !result { free(output) return 0 }
   result
}

fn _carry(any out, int pos) {
   mut p = pos-1
   while p >= 0 && load8(out,p) == 255 {
      store8(out,0,p)
      p -= 1
   }
   if p >= 0 { store8(out,load8(out,p)+1,p) }
}

;; State: [range, bottom, bit_count, output_position].
fn _bool(any out, list s, int prob, int value) {
   def split = 1 + (((int(s[0])-1)*prob)>>8)
   if value {
      s[1] = (int(s[1])+split)&0xffffffff
      s[0] = int(s[0])-split
   } else { s[0] = split }
   while int(s[0]) < 128 {
      s[0] = int(s[0])<<1
      if int(s[1]) & 0x80000000 { _carry(out,int(s[3])) }
      s[1] = (int(s[1])<<1)&0xffffffff
      s[2] = int(s[2])-1
      if int(s[2]) == 0 {
         store8(out,(int(s[1])>>24)&255,int(s[3]))
         s[3] = int(s[3])+1
         s[1] = int(s[1])&0xffffff
         s[2] = 8
      }
   }
}

fn _literal(any out, list s, int value, int n) {
   mut i = n-1
   while i >= 0 {
      _bool(out,s,128,(value>>i)&1)
      i -= 1
   }
}

fn _enc_signed(any out, list s, int value, int n) {
   _bool(out,s,128,value != 0 ? 1 : 0)
   if value != 0 {
      _literal(out,s,value,n)
      _bool(out,s,128,value < 0 ? 1 : 0)
   }
}

fn _flush(any out, list s) int {
   mut c = int(s[2])
   mut v = int(s[1])
   if v & (1 << (32-c)) { _carry(out,int(s[3])) }
   v = (v << (c & 7))&0xffffffff
   c = c >> 3
   while c > 0 { v = (v << 8)&0xffffffff c -= 1 }
   c = 4
   while c > 0 {
      store8(out,(v>>24)&255,int(s[3]))
      s[3] = int(s[3])+1
      v = (v << 8)&0xffffffff
      c -= 1
   }
   int(s[3])
}

;; Integer forward DCT in the VP8 inverse transform's scale.
def _fdct_matrix = [512,512,512,512,669,277,-277,-669,512,-512,-512,512,277,-669,669,-277]
def _wht_matrix = [1,1,1,1,1,1,-1,-1,1,-1,-1,1,1,-1,1,-1]
def _token_nodes = [[0,1],[0,1,2],[0,1,2,3,4],[0,1,2,3,4,5],[0,1,2,3,4,5],[0,1,2,3,6,7],[0,1,2,3,6,7],[0,1,2,3,6,8,9],[0,1,2,3,6,8,9],[0,1,2,3,6,8,10],[0,1,2,3,6,8,10],[0]]
def _token_bits = [2,6,28,58,59,60,61,124,125,126,127,0]

fn _round_div(int v,int d) int {
   v < 0 ? -((-v+d/2)/d) : (v+d/2)/d
}

fn _forward_into(int p,int source,int stride,int x,int y,int horizontal,int c,int fdct_m) {
   mut int k = 0
   while k < 16 {
      mut int sum = 0
      mut int j = 0
      while j < 4 {
         def int at = (y+(k>>2))*stride+x+j
         sum += (load8(source, at)-load8(p, at))*_ig(fdct_m, (k&3)*4+j)
         j += 1
      }
      _is(horizontal, k, sum)
      k += 1
   }
   k = 0
   while k < 16 {
      mut int sum = 0
      mut int j = 0
      while j < 4 {
         sum += _ig(horizontal, j*4+(k&3))*_ig(fdct_m, (k>>2)*4+j)
         j += 1
      }
      _is(c, k, _round_div(sum,524288))
      k += 1
   }
}

fn _fwht_into(int dc, int c, int wht_m) {
   mut int k = 0
   while k < 16 {
      mut int sum = 0
      mut int j = 0
      while j < 16 {
         sum += _ig(dc, j)*_ig(wht_m, (k>>2)*4+(j>>2))*_ig(wht_m, (k&3)*4+(j&3))
         j += 1
      }
      _is(c, k, _round_div(sum,2))
      k += 1
   }
}

fn _write_token(any out,list s,int base,int token,int prevzero,int def_probs,int tok_bits,int tok_off,int tok_len,int tok_nodes) {
   def int off = _ig(tok_off, token)
   def int nlen = _ig(tok_len, token)
   def int bits = _ig(tok_bits, token)
   mut int j = prevzero
   while j < nlen {
      _bool(out,s,_ig(def_probs, base+_ig(tok_nodes, off+j)),(bits>>(nlen-1-j))&1)
      j += 1
   }
}

fn _encode_coeff(any out,list s,int c,int plane,int ctx,int start,int dc,int ac,int zig,int bands,int catbase,int cat_off,int cat_len,int cat_prob,int def_probs,int tok_bits,int tok_off,int tok_len,int tok_nodes) int {
   mut int last = -1
   mut int i = start
   while i < 16 {
      def int k = _ig(zig, i)
      def int step = i==0 ? dc : ac
      ;; VP8 category 6 has eleven magnitude-extension bits.
      def int quantized = _round_div(_ig(c, k),step)
      def int clamped = max(-2114,min(2114,quantized))
      _is(c, k, clamped)
      if clamped != 0 { last = i }
      i += 1
   }
   mut int prevzero = 0
   i = start
   while i < 16 {
      def int base = ((plane*8+_ig(bands, i))*3+ctx)*11
      if i > last {
         _write_token(out,s,base,11,0,def_probs,tok_bits,tok_off,tok_len,tok_nodes)
         break
      }
      def int k = _ig(zig, i)
      def int v = _ig(c, k)
      def int mag = _abs(v)
      mut int token = mag
      if mag >= 5 {
         token = 5
         while token < 10 {
            if mag < _ig(catbase, token-4) { break }
            token += 1
         }
      }
      _write_token(out,s,base,token,prevzero,def_probs,tok_bits,tok_off,tok_len,tok_nodes)
      if token >= 5 {
         def int coff = _ig(cat_off, token-5)
         def int clen = _ig(cat_len, token-5)
         def int extra = mag-_ig(catbase, token-5)
         mut int j = 0
         while j < clen {
            _bool(out,s,_ig(cat_prob, coff+j),(extra>>(clen-1-j))&1)
            j += 1
         }
      }
      prevzero = 0
      if mag == 0 { ctx = 0 prevzero = 1 }
      else {
         _bool(out,s,128,v<0?1:0)
         ctx = mag==1?1:2
      }
      _is(c, k, v*(i==0?dc:ac))
      i += 1
   }
   last >= start ? 1 : 0
}

fn _context(int marks,int stride,int x,int y) int {
   (x>0?load8(marks, y*stride+x-1):0)+(y>0?load8(marks, (y-1)*stride+x):0)
}

fn encode(any img, list coeff_update_probs, int quality=75) any {
   "Encodes RGB/RGBA8 as native VP8 with an exact uncompressed ALPH plane when needed."
   if !is_dict(img) { return 0 }
   def w = int(img.get("width",0))
   def h = int(img.get("height",0))
   def ch = int(img.get("channels",0))
   def any data = img.get("data",0)
   if w<1 || h<1 || w>16383 || h>16383 || w*h>16777216 || (ch!=3 && ch!=4) || !is_str(data) { return 0 }
   if !_vp8_ensure_tables() { return 0 }
   def int zig_b = int(_VP8_ZIG_B)
   def int bands_b = int(_VP8_BANDS_B)
   def int catbase_b = int(_VP8_CATBASE_B)
   def int cat_off_b = int(_VP8_CAT_OFF_B)
   def int cat_len_b = int(_VP8_CAT_LEN_B)
   def int cat_prob_b = int(_VP8_CAT_PROB_B)
   def int def_probs_b = int(_VP8_DEF_PROBS_B)
   def int fdct_b = int(_VP8_FDCT_B)
   def int wht_b = int(_VP8_WHT_B)
   def int tok_bits_b = int(_VP8_TOK_BITS_B)
   def int tok_off_b = int(_VP8_TOK_OFF_B)
   def int tok_len_b = int(_VP8_TOK_LEN_B)
   def int tok_nodes_b = int(_VP8_TOK_NODES_B)
   def str pixels = data
   if pixels.len!=w*h*ch || coeff_update_probs.len!=1056 || quality<0 || quality>100 { return 0 }
   def mbw=(w+15)>>4
   def mbh=(h+15)>>4
   if mbw*mbh>65536 { return 0 }
   def stride=mbw*16
   def cs=mbw*8
   def luma_sz = stride*mbh*16
   def chroma_sz = cs*mbh*8
   def ys_buf = zalloc(luma_sz)
   def us_buf = zalloc(chroma_sz)
   def vs_buf = zalloc(chroma_sz)
   def y_buf = zalloc(luma_sz)
   def u_buf = zalloc(chroma_sz)
   def v_buf = zalloc(chroma_sz)
   def nz_y_buf = zalloc(mbw*mbh*16)
   def nz_y2_buf = zalloc(mbw*mbh)
   def nz_u_buf = zalloc(mbw*mbh*4)
   def nz_v_buf = zalloc(mbw*mbh*4)
   defer {
      if ys_buf { free(ys_buf) }
      if us_buf { free(us_buf) }
      if vs_buf { free(vs_buf) }
      if y_buf { free(y_buf) }
      if u_buf { free(u_buf) }
      if v_buf { free(v_buf) }
      if nz_y_buf { free(nz_y_buf) }
      if nz_y2_buf { free(nz_y2_buf) }
      if nz_u_buf { free(nz_u_buf) }
      if nz_v_buf { free(nz_v_buf) }
   }
   def us_acc = i64buf_new(chroma_sz)
   def vs_acc = i64buf_new(chroma_sz)
   def sc_dc = i64buf_new(16)
   def sc_y2 = i64buf_new(16)
   def sc_rdc = i64buf_new(16)
   def sc_hor = i64buf_new(16)
   def sc_c = i64buf_new(16)
   def sc_t = i64buf_new(16)
   def sc_o = i64buf_new(16)
   def sc_blks = i64buf_new(256)
   if !ys_buf || !us_buf || !vs_buf || !y_buf || !u_buf || !v_buf || !nz_y_buf || !nz_y2_buf || !nz_u_buf || !nz_v_buf ||
      !us_acc || !vs_acc || !sc_dc || !sc_y2 || !sc_rdc || !sc_hor || !sc_c || !sc_t || !sc_o || !sc_blks { return 0 }
   def int ys = int(ys_buf)
   def int us = int(us_buf)
   def int vs = int(vs_buf)
   def int y = int(y_buf)
   def int u = int(u_buf)
   def int v = int(v_buf)
   def int nz_y = int(nz_y_buf)
   def int nz_y2 = int(nz_y2_buf)
   def int nz_u = int(nz_u_buf)
   def int nz_v = int(nz_v_buf)
   def int uacc = int(us_acc)
   def int vacc = int(vs_acc)
   def int dc_buf = int(sc_dc)
   def int y2_buf = int(sc_y2)
   def int rdc_buf = int(sc_rdc)
   def int hor_buf = int(sc_hor)
   def int c_buf = int(sc_c)
   def int st = int(sc_t)
   def int so = int(sc_o)
   def int blks_buf = int(sc_blks)
   mut int zi = 0
   while zi < chroma_sz { _is(uacc, zi, 0) _is(vacc, zi, 0) zi += 1 }
   mut alpha_used=false
   mut yy=0
   while yy<mbh*16 {
      mut xx=0
      while xx<stride {
         def at=((yy<h?yy:h-1)*w+(xx<w?xx:w-1))*ch
         if ch==4 && load8(pixels,at+3)!=255 { alpha_used=true }
         def r=load8(pixels,at)
         def g=load8(pixels,at+1)
         def b=load8(pixels,at+2)
         store8(ys, _vp8_clip(((66*r+129*g+25*b+128)>>8)+16,255), yy*stride+xx)
         def ci=(yy>>1)*cs+(xx>>1)
         _is(uacc, ci, _ig(uacc, ci)+(-38*r-74*g+112*b))
         _is(vacc, ci, _ig(vacc, ci)+(112*r-94*g-18*b))
         xx+=1
      }
      yy+=1
   }
   mut i=0
   while i<chroma_sz {
      store8(us, _vp8_clip(((_ig(uacc, i)+512)>>10)+128,255), i)
      store8(vs, _vp8_clip(((_ig(vacc, i)+512)>>10)+128,255), i)
      i+=1
   }
   def q=100-quality
   def dq=int(_dc_qlookup[q])
   def aq=int(_ac_qlookup[q])
   def y2dq=dq*2
   def y2aq=aq*155/100<8?8:aq*155/100
   def first=zalloc(4096+mbw*mbh*4)
   def tokens=zalloc(4096+mbw*mbh*2048)
   if !first || !tokens { free(first,tokens) return 0 }
   mut s = [255,0,24,0]
   ;; Keyframe color space/clamping, segmentation, simple filter, no loop
   ;; filter deltas, one token partition, quality-derived qindex, no deltas.
   _bool(first,s,128,0)
   _bool(first,s,128,0)
   _bool(first,s,128,0)
   _bool(first,s,128,1)
   _literal(first,s,0,6)
   _literal(first,s,0,3)
   _bool(first,s,128,0)
   _literal(first,s,0,2)
   _literal(first,s,q,7)
   _enc_signed(first,s,0,4)
   _enc_signed(first,s,0,4)
   _enc_signed(first,s,0,4)
   _enc_signed(first,s,0,4)
   _enc_signed(first,s,0,4)
   _bool(first,s,128,0)
   ;; All 1056 coefficient probability updates are absent.
   mut j = 0
   while j < 1056 {
      _bool(first,s,int(coeff_update_probs[j]),0)
      j += 1
   }
   _bool(first,s,128,0) ;; no skip flag
   mut t=[255,0,24,0]
   mut my=0
   while my<mbh {
      mut mx=0
      while mx<mbw {
         _bool(first,s,145,1)
         _bool(first,s,156,0)
         _bool(first,s,163,0)
         _bool(first,s,142,0)
         _predict(y,stride,mx*16,my*16,16,0,false)
         i=0
         while i<16 {
            _forward_into(y,ys,stride,mx*16+(i&3)*4,my*16+(i>>2)*4,hor_buf,c_buf,fdct_b)
            _is(dc_buf, i, _ig(c_buf, 0))
            mut int k = 0
            while k < 16 { _is(blks_buf, i * 16 + k, _ig(c_buf, k)) k += 1 }
            i+=1
         }
         _fwht_into(dc_buf, y2_buf, wht_b)
         def m=my*mbw+mx
         store8(nz_y2, _encode_coeff(tokens,t,y2_buf,1,_context(nz_y2,mbw,mx,my),0,y2dq,y2aq,zig_b,bands_b,catbase_b,cat_off_b,cat_len_b,cat_prob_b,def_probs_b,tok_bits_b,tok_off_b,tok_len_b,tok_nodes_b), m)
         _iwht_into(y2_buf, st, rdc_buf)
         i=0
         while i<16 {
            def bx=mx*4+(i&3)
            def by=my*4+(i>>2)
            mut int k = 0
            while k < 16 { _is(c_buf, k, _ig(blks_buf, i * 16 + k)) k += 1 }
            store8(nz_y, _encode_coeff(tokens,t,c_buf,0,_context(nz_y,mbw*4,bx,by),1,dq,aq,zig_b,bands_b,catbase_b,cat_off_b,cat_len_b,cat_prob_b,def_probs_b,tok_bits_b,tok_off_b,tok_len_b,tok_nodes_b), by*mbw*4+bx)
            _is(c_buf, 0, _ig(rdc_buf, i))
            _add(y,stride,bx*4,by*4,c_buf,st,so)
            i+=1
         }
         mut plane=0
         while plane<2 {
            def int buf=plane==0?u:v
            def int src=plane==0?us:vs
            def int marks=plane==0?nz_u:nz_v
            _predict(buf,cs,mx*8,my*8,8,0,false)
            i=0
            while i<4 {
               def bx=mx*2+(i&1)
               def by=my*2+(i>>1)
               _forward_into(buf,src,cs,bx*4,by*4,hor_buf,c_buf,fdct_b)
               store8(marks, _encode_coeff(tokens,t,c_buf,2,_context(marks,mbw*2,bx,by),0,dq,aq,zig_b,bands_b,catbase_b,cat_off_b,cat_len_b,cat_prob_b,def_probs_b,tok_bits_b,tok_off_b,tok_len_b,tok_nodes_b), by*mbw*2+bx)
               _add(buf,cs,bx*4,by*4,c_buf,st,so)
               i+=1
            }
            plane+=1
         }
         mx+=1
      }
      my+=1
   }
   def coded_first_size=_flush(first,s)
   def first_size=coded_first_size+4
   def token_size=_flush(tokens,t)+4
   if first_size>0x7ffff { free(first,tokens) return 0 }
   def chunk_size = 10 + first_size + token_size
   def alpha_size=1+w*h
   def extra=alpha_used?18+8+alpha_size+(alpha_size&1):0
   def vp8_offset=12+extra
   def total = vp8_offset+8+chunk_size+(chunk_size&1)
   def out = malloc(total+32)
   if !out { free(first, tokens) return 0 }
   memset(out,0,total+32)
   ;; RIFF/WEBP header, optional extended header and raw alpha plane.
   store8(out,82,0) store8(out,73,1) store8(out,70,2) store8(out,70,3)
   def riff_size = total-8
   store8(out,riff_size&255,4) store8(out,(riff_size>>8)&255,5)
   store8(out,(riff_size>>16)&255,6) store8(out,(riff_size>>24)&255,7)
   store8(out,87,8) store8(out,69,9) store8(out,66,10) store8(out,80,11)
   if alpha_used {
      store8(out,86,12) store8(out,80,13) store8(out,56,14) store8(out,88,15)
      store8(out,10,16)
      store8(out,16,20)
      store8(out,(w-1)&255,24) store8(out,((w-1)>>8)&255,25) store8(out,((w-1)>>16)&255,26)
      store8(out,(h-1)&255,27) store8(out,((h-1)>>8)&255,28) store8(out,((h-1)>>16)&255,29)
      store8(out,65,30) store8(out,76,31) store8(out,80,32) store8(out,72,33)
      store8(out,alpha_size&255,34) store8(out,(alpha_size>>8)&255,35)
      store8(out,(alpha_size>>16)&255,36) store8(out,(alpha_size>>24)&255,37)
      ;; ALPH header=0: no compression, filtering or preprocessing.
      i=0
      while i<w*h {
         store8(out,load8(pixels,i*4+3),39+i)
         i+=1
      }
   }
   def payload=vp8_offset+8
   store8(out,86,vp8_offset) store8(out,80,vp8_offset+1) store8(out,56,vp8_offset+2) store8(out,32,vp8_offset+3)
   store8(out,chunk_size&255,vp8_offset+4) store8(out,(chunk_size>>8)&255,vp8_offset+5)
   store8(out,(chunk_size>>16)&255,vp8_offset+6) store8(out,(chunk_size>>24)&255,vp8_offset+7)
   def tag = (first_size<<5)|0x10
   store8(out,tag&255,payload) store8(out,(tag>>8)&255,payload+1) store8(out,(tag>>16)&255,payload+2)
   store8(out,157,payload+3) store8(out,1,payload+4) store8(out,42,payload+5)
   store8(out,w&255,payload+6) store8(out,(w>>8)&63,payload+7)
   store8(out,h&255,payload+8) store8(out,(h>>8)&63,payload+9)
   mut k = 0
   while k < coded_first_size { store8(out,load8(first,k),payload+10+k) k += 1 }
   k=0
   while k<token_size { store8(out,load8(tokens,k),payload+10+first_size+k) k+=1 }
   def str result=init_str(out,total)
   free(first,tokens)
   result
}

;; ------------------------------------------------------------------ VP8L ----
;; WebP lossless bitstream decoder and encoder.

fn _bits(list s, int n) int {
   if s[3] || s[1] + n > s[2] {
      s[3] = true
      return 0
   }
   def str input = s[0]
   mut int p = s[1]
   mut int v = 0
   mut i = 0
   while i < n {
      v = v | ((load8(input, p >> 3) >> (p & 7)) & 1) << i
      p += 1
      i += 1
   }
   s[1] = p
   v
}

;; VP8L prefix codes are canonical Huffman codes built by the shared module.
;; Code bits arrive most-significant first, one stream bit at a time. A tree
;; must be non-empty, a lone symbol must have code length 1 (it then reads
;; zero bits), and any other tree must fill its code space exactly.
fn _tree(ptr lengths, int n) any {
   if n < 1 { return 0 }
   mut used = 0
   mut max_len = 0
   mut i = 0
   while i < n {
      def len = load8(lengths, i)
      if len > 0 {
         used += 1
         if len > max_len { max_len = len }
      }
      i += 1
   }
   if used == 0 || (used == 1 && max_len != 1) { return 0 }
   huffman.canonical(lengths, n, 15, false, true, true)
}

fn _symbol(list s, any t) int {
   if !t {
      s[3] = true
      return 0
   }
   def single = int(t[5])
   if single >= 0 { return single }
   def counts = t[0]
   def first = t[1]
   def offsets = t[3]
   def symbols = t[4]
   def max_len = int(t[6])
   mut code = 0
   mut k = 1
   while k <= max_len {
      code = (code << 1) | _bits(s, 1)
      if s[3] { return 0 }
      def d = code - int(first[k])
      if d >= 0 && d < int(counts[k]) { return int(symbols[int(offsets[k]) + d]) }
      k += 1
   }
   s[3] = true
   0
}

fn _l_read_tree(list s, int n) any {
   def lens = zalloc(n)
   if !lens { return 0 }
   defer { free(lens) }
   if _bits(s, 1) {
      def count = 1 + _bits(s, 1)
      def a = _bits(s, 1) ? _bits(s, 8) : _bits(s, 1)
      if a >= n { return 0 }
      store8(lens, 1, a)
      if count == 2 {
         def b = _bits(s, 8)
         if b >= n || b == a { return 0 }
         store8(lens, 1, b)
      }
   } else {
      def order = [17,18,0,1,2,3,4,5,16,6,7,8,9,10,11,12,13,14,15]
      def cl = zalloc(19)
      if !cl { return 0 }
      defer { free(cl) }
      def nc = 4 + _bits(s, 4)
      mut j = 0
      while j < nc {
         store8(cl, _bits(s, 3), order[j])
         j += 1
      }
      def ct = _tree(cl, 19)

      if !ct { return 0 }
      mut max_codes = n
      if _bits(s, 1) {
         max_codes = 2 + _bits(s, 2 + 2 * _bits(s, 3))
         if max_codes > n { return 0 }
      }
      mut i = 0
      mut prev = 8
      while i < n && max_codes > 0 && !s[3] {
         max_codes -= 1
         def v = _symbol(s, ct)
         if v < 16 {
            store8(lens, v, i)
            i += 1
            if v { prev = v }
         } else {
            mut run = 0
            mut val = 0
            if v == 16 { run = 3 + _bits(s, 2)
         val = prev }
            elif v == 17 { run = 3 + _bits(s, 3) }
            else { run = 11 + _bits(s, 7) }
            if i + run > n { return 0 }
            while run > 0 {
               store8(lens, val, i)
               i += 1
               run -= 1
            }
         }
      }
   }
   if s[3] { return 0 }
   _tree(lens, n)
}

fn _prefix(list s, int code) int {
   if code < 4 { return code + 1 }
   def n = (code - 2) >> 1
   (((2 + (code & 1)) << n) + _bits(s, n) + 1)
}

;; Spatial distance codes ordered by the VP8L format.
fn _distance(int code, int w) int {
   if code > 120 { return code - 120 }
   def plane = [
      0x18,0x07,0x17,0x19,0x28,0x06,0x27,0x29,0x16,0x1a,
      0x26,0x2a,0x38,0x05,0x37,0x39,0x15,0x1b,0x36,0x3a,
      0x25,0x2b,0x48,0x04,0x47,0x49,0x14,0x1c,0x35,0x3b,
      0x46,0x4a,0x24,0x2c,0x58,0x45,0x4b,0x34,0x3c,0x03,
      0x57,0x59,0x13,0x1d,0x56,0x5a,0x23,0x2d,0x44,0x4c,
      0x55,0x5b,0x33,0x3d,0x68,0x02,0x67,0x69,0x12,0x1e,
      0x66,0x6a,0x22,0x2e,0x54,0x5c,0x43,0x4d,0x65,0x6b,
      0x32,0x3e,0x78,0x01,0x77,0x79,0x53,0x5d,0x11,0x1f,
      0x64,0x6c,0x42,0x4e,0x76,0x7a,0x21,0x2f,0x75,0x7b,
      0x31,0x3f,0x63,0x6d,0x52,0x5e,0x00,0x74,0x7c,0x41,
      0x4f,0x10,0x20,0x62,0x6e,0x30,0x73,0x7d,0x51,0x5f,
      0x40,0x72,0x7e,0x61,0x6f,0x50,0x71,0x7f,0x60,0x70
   ]
   def p = plane[code - 1]
   def d = (p >> 4) * w + 8 - (p & 15)
   d < 1 ? 1 : d
}

fn _l_add(int a, int b) int {
   (((a & 0x00ff00ff) + (b & 0x00ff00ff)) & 0x00ff00ff) |
   (((a & 0xff00ff00) + (b & 0xff00ff00)) & 0xff00ff00)
}

fn _stream(list s, int w, int h, bool top) any {
   mut cb = 0
   if _bits(s, 1) {
      cb = _bits(s, 4)
      if cb < 1 || cb > 11 { return 0 }
   }
   def cn = cb ? (1 << cb) : 0
   mut cache = 0
   if cn { cache = zalloc(cn * 4)
         if !cache { return 0 } }
   defer { if cache { free(cache) } }
   mut meta = 0
   mut mb = 0
   mut mw = 0
   mut groups = 1
   if top && _bits(s, 1) {
      mb = 2 + _bits(s, 3)
      mw = (w + (1 << mb) - 1) >> mb
      def mh = (h + (1 << mb) - 1) >> mb
      meta = _stream(s, mw, mh, false)
      if !meta { return 0 }
      mut j = 0
      while j < mw * mh {
         def g = (load32(meta, j * 4) >> 8) & 65535
         if g >= groups { groups = g + 1 }
         j += 1
      }
   }
   defer { if meta { free(meta) } }
   ;; Bound the Huffman metadata allocation on untrusted input.
   if groups > 4096 { return 0 }
   mut trees = []
   mut i = 0
   while i < groups {

      def g = _l_read_tree(s, 280 + cn)

      def r = _l_read_tree(s, 256)
      def b = _l_read_tree(s, 256)
      def a = _l_read_tree(s, 256)
      def d = _l_read_tree(s, 40)
      if !g || !r || !b || !a || !d || s[3] { return 0 }
      trees.append([g,r,b,a,d])
      i += 1
   }
   def out = malloc(w * h * 4 + 32)
   if !out { return 0 }
   i = 0
   while i < w * h && !s[3] {
      mut group = 0
      if meta { group = (load32(meta, (((i / w) >> mb) * mw + ((i % w) >> mb)) * 4) >> 8) & 65535 }
      def t = trees[group]

      def g = _symbol(s, t[0])
      mut p = 0
      mut run = 1
      mut distance = 0
      if g < 256 {
         def r = _symbol(s, t[1])
         def b = _symbol(s, t[2])
         def a = _symbol(s, t[3])
         p = (a << 24) | (r << 16) | (g << 8) | b
      } elif g < 280 {
         run = _prefix(s, g - 256)
         def dc = _symbol(s, t[4])
         def dp = _prefix(s, dc)
         distance = _distance(dp, w)

         if distance > i || distance < 1 || run > w * h - i { s[3] = true
         break }
      } else {
         if g - 280 >= cn { s[3] = true
         break }
         p = load32(cache, (g - 280) * 4)
      }
      while run > 0 {
         if distance { p = load32(out, (i - distance) * 4) }
         store32(out, p, i * 4)
         if cache {
            def key = ((p * 0x1e35a7bd) & 0xffffffff) >> (32 - cb)
            store32(cache, p, key * 4)
         }
         i += 1
         run -= 1
      }
   }
   if s[3] { free(out)
         return 0 }
   out
}

fn _signed8(int v) int {
   def b = v & 255
   b >= 128 ? b - 256 : b
}

fn _l_clip8(int v) int {
   v < 0 ? 0 : (v > 255 ? 255 : v)
}

fn _avg(int a, int b) int {
   (a & b) + (((a ^ b) & 0xfefefefe) >> 1)
}

fn _l_abs(int v) int { v < 0 ? -v : v }

fn _l_predict(int mode, int l, int t, int tl, int tr) int {
   if mode == 0 { return 0xff000000 }
   if mode == 1 { return l }
   if mode == 2 { return t }
   if mode == 3 { return tr }
   if mode == 4 { return tl }
   if mode == 5 { return _avg(_avg(l,tr),t) }
   if mode == 6 { return _avg(l,tl) }
   if mode == 7 { return _avg(l,t) }
   if mode == 8 { return _avg(tl,t) }
   if mode == 9 { return _avg(t,tr) }
   if mode == 10 { return _avg(_avg(l,tl),_avg(t,tr)) }
   if mode == 11 {
      mut dl = 0
      mut dt = 0
      mut k = 0
      while k < 32 {
         dl += _l_abs(((t >> k) & 255) - ((tl >> k) & 255))
         dt += _l_abs(((l >> k) & 255) - ((tl >> k) & 255))
         k += 8
      }
      ;; Select compares distance to L+T-TL; ties select T.
      return dl < dt ? l : t
   }
   mut p = 0
   mut k = 0
   while k < 32 {
      def a = (l >> k) & 255
      def b = (t >> k) & 255
      def c = (tl >> k) & 255
      mut v = a + b - c
      if mode == 13 {
         def m = (a+b) >> 1
         def d = m-c
         ;; Integer division toward zero.
         v = m + (d < 0 ? -((-d) >> 1) : (d >> 1))
      }
      p = p | (_l_clip8(v) << k)
      k += 8
   }
   p
}

fn _inverse_predict(any pix, int w, int h, any map, int bits, int mw) bool {
   mut y = 0
   while y < h {
      mut x = 0
      while x < w {
         def i = (y*w+x)*4
         mut p = 0xff000000
         if y == 0 {
            if x > 0 { p = load32(pix,i-4) }
         } elif x == 0 {
            p = load32(pix,i-w*4)
         } else {
            def mode = (load32(map,((y >> bits)*mw+(x >> bits))*4) >> 8) & 255
            if mode > 13 { return false }
            ;; At the right edge, TR wraps to the current row first pixel.
            p = _l_predict(mode,load32(pix,i-4),load32(pix,i-w*4),
               load32(pix,i-w*4-4),load32(pix,i-w*4+4))
         }
         store32(pix,_l_add(load32(pix,i),p),i)
         x += 1
      }
      y += 1
   }
   true
}

fn _inverse_color(any pix, int w, int h, any map, int bits, int mw) any {
   mut y = 0
   while y < h {
      mut x = 0
      while x < w {
         def i = (y*w+x)*4
         def m = load32(map,((y >> bits)*mw+(x >> bits))*4)
         def p = load32(pix,i)
         ;; RFC 9649 requires signed int8 channels as well as multipliers.
         def g = _signed8(p >> 8)
         def r = (((p >> 16) & 255) + ((_signed8(m)*g) >> 5)) & 255
         def b = ((p & 255) + ((_signed8(m >> 8)*g) >> 5) + ((_signed8(m >> 16)*_signed8(r)) >> 5)) & 255
         store32(pix,(p & 0xff00ff00) | (r << 16) | b,i)
         x += 1
      }
      y += 1
   }
}

fn decode_lossless(str data, int offset, int size) any {
   if offset < 0 || size < 5 || offset + size > data.len || load8(data, offset) != 0x2f { return 0 }
   def s = [data, (offset + 1) * 8, (offset + size) * 8, false]
   def w = 1 + _bits(s, 14)
   def h = 1 + _bits(s, 14)
   _bits(s, 1)
   def ver = _bits(s, 3)

   if ver || w * h > 16777216 { return 0 }
   mut cw = w
   mut palette = 0
   mut pack = 0
   mut seen = 0
   mut transforms = []
   defer {
      mut j = 0
      while j < transforms.len {
         def list t = transforms[j]
         def any map = t[4]
         if map { free(map) }
         j += 1
      }
   }
   while _bits(s, 1) && !s[3] {
      def kind = _bits(s, 2)
      if seen & (1 << kind) { return 0 }
      seen = seen | (1 << kind)
      if kind == 3 {
         def n = 1 + _bits(s, 8)
         palette = _stream(s, n, 1, false)
         if !palette { return 0 }
         mut j = 1
         while j < n {
            store32(palette, _l_add(load32(palette, j*4), load32(palette, (j-1)*4)), j*4)
            j += 1
         }
         pack = n <= 2 ? 3 : (n <= 4 ? 2 : (n <= 16 ? 1 : 0))
         transforms.append([kind, cw, n, pack, palette])
         cw = (cw + (1 << pack) - 1) >> pack
      } elif kind == 2 {
         transforms.append([kind, cw, 0, 0, 0])
      } else {
         def bits = 2 + _bits(s,3)
         def mw = (cw + (1 << bits)-1) >> bits
         def mh = (h + (1 << bits)-1) >> bits
         def map = _stream(s,mw,mh,false)
         if !map { return 0 }
         transforms.append([kind,cw,mw,bits,map])
      }
   }

   mut pix = _stream(s, cw, h, true)
   if !pix { return 0 }
   mut ti = transforms.len - 1
   while ti >= 0 {
      def list t = transforms[ti]

      if t[0] == 3 {

         def int tw = t[1]
         def int tn = t[2]
         def int tb = t[3]

         def expanded = malloc(tw * h * 4 + 32)
         if !expanded { free(pix)
         return 0 }
         mut y = 0
         while y < h {
            mut x = 0
            while x < tw {

               def bits = 8 >> tb
               def idx = (load32(pix, (y*cw + (x >> tb))*4) >> (8 + (x & ((1 << tb)-1))*bits)) & ((1 << bits)-1)

               mut value = 0
               if idx < tn { value = load32(palette, idx*4) }
               store32(expanded, value, (y*tw+x)*4)
               x += 1
            }
            y += 1
         }

         free(pix)
         pix = expanded
         cw = tw
      } elif t[0] == 0 {
         def int bits = t[3]
         def int mw = t[2]
         def any map = t[4]
         if !_inverse_predict(pix,cw,h,map,bits,mw) {
            free(pix)
            return 0
         }
      } elif t[0] == 1 {
         def int bits = t[3]
         def int mw = t[2]
         def any map = t[4]
         _inverse_color(pix,cw,h,map,bits,mw)
      } else {
         mut j = 0
         while j < cw*h {
            def p = load32(pix, j*4)
            def g = (p >> 8) & 255
            store32(pix, _l_add(p, (g << 16) | g), j*4)
            j += 1
         }
      }
      ti -= 1
   }

   mut j = 0
   while j < w*h {
      def p = load32(pix, j*4)
      store32(pix, (p & 0xff00ff00) | ((p >> 16) & 255) | ((p & 255) << 16), j*4)
      j += 1
   }

   def str pixels = init_str(pix,w*h*4)

   return _image(pixels, w, h)
}

fn _image(str rgba, int w, int h) dict {
   mut out = {}
   out["data"] = rgba
   out["width"] = w
   out["height"] = h
   out["channels"] = 4
   out
}

fn _put(any out, int bitpos, int value, int count) int {
   mut i = 0
   while i < count {
      if (value >> i) & 1 { store8(out, load8(out, bitpos >> 3) | (1 << (bitpos & 7)), bitpos >> 3) }
      bitpos += 1
      i += 1
   }
   bitpos
}

;; Complete tree with `split` symbols of `short_len` and the remainder
;; `long_len`. The code-length alphabet uses one or two one-bit symbols.
fn _full_tree(any out, int bitpos, int n, int split, int short_len, int long_len) int {
   bitpos = _put(out,bitpos,0,1)
   ;; Code-length alphabet order is 17,18,0..5,16,6..15.
   def order = [17,18,0,1,2,3,4,5,16,6,7,8,9,10,11,12,13,14,15]
   mut short_index = 0
   mut long_index = 0
   mut oi = 0
   while oi < 19 {
      if order[oi] == short_len { short_index = oi }
      if order[oi] == long_len { long_index = oi }
      oi += 1
   }
   def nc = split == n ? short_index+1 : long_index+1
   bitpos = _put(out,bitpos,nc-4,4)
   oi = 0
   while oi < nc {
      bitpos = _put(out,bitpos,(oi == short_index || (split < n && oi == long_index)) ? 1 : 0,3)
      oi += 1
   }
   bitpos = _put(out,bitpos,0,1)
   if split < n {
      mut i = 0
      while i < n {
         bitpos = _put(out,bitpos,i < split ? 0 : 1,1)
         i += 1
      }
   }
   bitpos
}

fn _reverse(int code, int n) int {
   mut out = 0
   mut i = 0
   while i < n {
      out = (out << 1) | ((code >> i) & 1)
      i += 1
   }
   out
}

fn _l_literal(any out, int bitpos, int symbol, int split) int {
   mut code = symbol
   mut n = 8
   if symbol >= split {
      code = (split << 1) + symbol - split
      n = 9
   }
   _put(out,bitpos,_reverse(code,n),n)
}

fn _distance_symbol(any out, int bitpos, int symbol) int {
   mut code = symbol
   mut n = 5
   if symbol >= 24 {
      code = 48 + symbol - 24
      n = 6
   }
   _put(out,bitpos,_reverse(code,n),n)
}

;; Return [prefix-code, extra-value, extra-bit-count] for a VP8L prefix value.
fn _prefix_code(int value, int limit) list {
   mut code = 0
   while code < limit {
      mut base = code + 1
      mut n = 0
      if code >= 4 {
         n = (code - 2) >> 1
         base = ((2 + (code & 1)) << n) + 1
      }
      if value >= base && value < base + (1 << n) {
         return [code,value-base,n]
      }
      code += 1
   }
   [0,0,0]
}

fn encode_lossless(any img) any {
   "Encodes arbitrary RGBA8 images as lossless WebP using canonical Huffman trees and LZ77."
   if !is_dict(img) { return 0 }
   def w = int(img.get("width",0))
   def h = int(img.get("height",0))
   def ch = int(img.get("channels",0))
   def any pixels = img.get("data",0)
   if w < 1 || h < 1 || w > 16384 || h > 16384 || w*h > 16777216 || ch != 4 || !is_str(pixels) || pixels.len != w*h*4 { return 0 }
   def count = w*h
   ;; VP8L header + complete trees + literal and LZ77 symbols.
   def raw = zalloc(count*5+2048)
   if !raw { return 0 }
   store8(raw,0x2f,0)
   mut bitpos = 8
   bitpos = _put(raw,bitpos,w-1,14)
   bitpos = _put(raw,bitpos,h-1,14)
   mut alpha_used = false
   mut ai = 0
   while ai < count {
      if load8(pixels,ai*4+3) != 255 { alpha_used = true }
      ai += 1
   }
   bitpos = _put(raw,bitpos,alpha_used ? 1 : 0,1)
   bitpos = _put(raw,bitpos,0,3)
   ;; No transforms; enable a 16-entry color cache, with no meta-Huffman image.
   bitpos = _put(raw,bitpos,0,1)
   bitpos = _put(raw,bitpos,1,1)
   bitpos = _put(raw,bitpos,4,4)
   bitpos = _put(raw,bitpos,0,1)
   bitpos = _full_tree(raw,bitpos,296,216,8,9)
   bitpos = _full_tree(raw,bitpos,256,256,8,9)
   bitpos = _full_tree(raw,bitpos,256,256,8,9)
   bitpos = _full_tree(raw,bitpos,256,256,8,9)
   bitpos = _full_tree(raw,bitpos,40,24,5,6)
   def hash_table = zalloc(65536*4)
   if !hash_table {
      free(raw)
      return 0
   }
   def color_cache = zalloc(16*4)
   if !color_cache {
      free(raw)
      free(hash_table)
      return 0
   }
   mut pi = 0
   while pi < count {
      def pixel = load32(pixels,pi*4)
      ;; VP8L's internal pixel word is A:R:G:B; packed RGBA input is A:B:G:R.
      def cache_pixel = (pixel & 0xff00ff00) | ((pixel >> 16) & 255) | ((pixel & 255) << 16)
      def hash = ((pixel * 0x1e35a7bd) & 0xffffffff) >> 16
      def previous = load32(hash_table,hash*4)-1
      mut match_len = 0
      mut distance = 0
      if previous >= 0 {
         distance = pi-previous
         if distance > 0 && distance <= 1048456 {
            while match_len < 4096 && pi+match_len < count && load32(pixels,(previous+match_len)*4) == load32(pixels,(pi+match_len)*4) {
               match_len += 1
            }
         }
      }
      if match_len >= 3 {
         def length_code = _prefix_code(match_len,24)
         def distance_code = _prefix_code(distance+120,40)
         bitpos = _l_literal(raw,bitpos,256+int(length_code[0]),216)
         bitpos = _put(raw,bitpos,int(length_code[1]),int(length_code[2]))
         bitpos = _distance_symbol(raw,bitpos,int(distance_code[0]))
         bitpos = _put(raw,bitpos,int(distance_code[1]),int(distance_code[2]))
         mut k = 0
         while k < match_len {
            def p = load32(pixels,(pi+k)*4)
            def cp = (p & 0xff00ff00) | ((p >> 16) & 255) | ((p & 255) << 16)
            def h = ((p * 0x1e35a7bd) & 0xffffffff) >> 16
            def ck = ((cp * 0x1e35a7bd) & 0xffffffff) >> 28
            store32(color_cache,cp,ck*4)
            store32(hash_table,pi+k+1,h*4)
            k += 1
         }
         pi += match_len
      } else {
         def cache_key = ((cache_pixel * 0x1e35a7bd) & 0xffffffff) >> 28
         if load32(color_cache,cache_key*4) == cache_pixel {
            bitpos = _l_literal(raw,bitpos,280+cache_key,216)
         } else {
            def gv = load8(pixels,pi*4+1)
            def rv = load8(pixels,pi*4)
            def bv = load8(pixels,pi*4+2)
            def av = load8(pixels,pi*4+3)
            bitpos = _l_literal(raw,bitpos,gv,216)
            bitpos = _l_literal(raw,bitpos,rv,256)
            bitpos = _l_literal(raw,bitpos,bv,256)
            bitpos = _l_literal(raw,bitpos,av,256)
         }
         store32(color_cache,cache_pixel,cache_key*4)
         store32(hash_table,pi+1,hash*4)
         pi += 1
      }
   }
   def payload_size = (bitpos+7)>>3
   def total = 12 + 8 + payload_size + (payload_size & 1)
   def result = malloc(total+32)
   if !result {
      free(raw)
      free(hash_table)
      free(color_cache)
      return 0
   }
   store8(result,82,0)
   store8(result,73,1)
   store8(result,70,2)
   store8(result,70,3)
   def riff_size = total-8
   store8(result,riff_size&255,4)
   store8(result,(riff_size>>8)&255,5)
   store8(result,(riff_size>>16)&255,6)
   store8(result,(riff_size>>24)&255,7)
   store8(result,87,8)
   store8(result,69,9)
   store8(result,66,10)
   store8(result,80,11)
   store8(result,86,12)
   store8(result,80,13)
   store8(result,56,14)
   store8(result,76,15)
   store8(result,payload_size&255,16)
   store8(result,(payload_size>>8)&255,17)
   store8(result,(payload_size>>16)&255,18)
   store8(result,(payload_size>>24)&255,19)
   mut j = 0
   while j < payload_size {
      store8(result,load8(raw,j),20+j)
      j += 1
   }
   if payload_size & 1 {
      store8(result,0,20+payload_size)
   }
   free(raw)
   free(hash_table)
   free(color_cache)
   init_str(result,total)
}
