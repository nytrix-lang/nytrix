;; Keywords: data compression webp vp8 vp8l alph lossy lossless decode encode
;; Native WebP bitstreams: VP8 lossy keyframes, VP8L lossless, ALPH planes.
;; References:
;; - RFC 6386 (VP8 data format and decoding guide)
;; - RFC 9649 (WebP image format, VP8L and ALPH)
;; - core.math.parse.data.huffman
;; - core.math.parse.img.webp
module core.math.parse.data.vp8(decode, encode, coeff_update_probs, decode_alpha, decode_lossless, encode_lossless)
use core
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

;; State: range, value, next byte, end, consumed bits, error.
fn _reader(str data, int start, int end) list {
   if start + 2 > end { return [255,0,end,end,0,1] }
   [255, (load8(data,start)<<8)|load8(data,start+1),start+2,end,0,0]
}
fn _bit(str data, list b, int p) int {
   def int split = 1 + (((int(b[0])-1)*p)>>8)
   mut int r = split
   mut int v = int(b[1])
   mut result = 0
   if v >= (split<<8) {
      result = 1
      r = int(b[0])-split
      v = v - (split<<8)
   }
   mut int count = int(b[4])
   mut int pos = int(b[2])
   while r < 128 {
      r = r << 1
      v = v << 1
      count += 1
      if count == 8 {
         count = 0
         if pos < b[3] { v = v | load8(data,pos) }
         ;; A bounded zero tail is needed to finish VP8 boolean decoding at
         ;; partition EOF; reject a stream that consumes beyond that padding.
         elif pos >= b[3]+8 { b[5] = 1 }
         pos += 1
      }
   }
   b[0] = r
   b[1] = v
   b[2] = pos
   b[4] = count
   result
}
fn _uint(str data,list b,int n) int {
   mut v = 0
   mut i = 0
   while i < n {
      v = (v<<1) | _bit(data,b,128)
      i += 1
   }
   v
}
fn _signed(str data,list b,int n) int {
   if !_bit(data,b,128) { return 0 }
   def v = _uint(data,b,n)
   if _bit(data,b,128) { return -v }
   v
}
fn _read_tree(str data,list b,list tree,list probs,int base,int start) int {
   mut int i = start
   while true {
      i = int(tree[i + _bit(data,b,int(probs[base+(i>>1)]))])
      if i <= 0 { return -i }
   }
   0
}
fn _clip(int v,int hi) int {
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
fn _coeff(str data,list b,list probs,int plane,int ctx,int start,int dc,int ac) list {
   def c = _zeros(16)
   mut i = start
   mut prevzero = 0
   while i < 16 {
      def int base = ((plane*8+int(_bands[i]))*3+ctx)*11
      def tok = _read_tree(data,b,_tree,probs,base,prevzero*2)
      if tok == 11 { break }
      mut v = tok
      if tok >= 5 {
         def cat = tok-5
         def list ps = _cats[cat]
         mut j = 0
         v = 0
         while j < ps.len {
            v = (v<<1)|_bit(data,b,ps[j])
            j += 1
         }
         v += int(_catbase[cat])
      }
      prevzero = 0
      if v == 0 { ctx = 0 prevzero = 1 }
      else {
         ctx = 2
         if v == 1 { ctx = 1 }
         if _bit(data,b,128) { v = -v }
         if i == 0 { v *= dc } else { v *= ac }
         c[int(_zig[i])] = v
      }
      i += 1
   }
   c
}
fn _nonzero(list c) int {
   mut i = 0
   while i < 16 {
      if c[i] != 0 { return 1 }
      i += 1
   }
   0
}
fn _idct(list c) list {
   def t = _zeros(16)
   def o = _zeros(16)
   mut i = 0
   while i < 4 {
      def a = c[i]+c[i+8]
      def b = c[i]-c[i+8]
      def cc = ((c[i+4]*35468)>>16)-c[i+12]-((c[i+12]*20091)>>16)
      def d = c[i+4]+((c[i+4]*20091)>>16)+((c[i+12]*35468)>>16)
      t[i]=a+d
      t[i+4]=b+cc
      t[i+8]=b-cc
      t[i+12]=a-d
      i += 1
   }
   i = 0
   while i < 16 {
      def a=t[i]+t[i+2]
      def b=t[i]-t[i+2]
      def cc=((t[i+1]*35468)>>16)-t[i+3]-((t[i+3]*20091)>>16)
      def d=t[i+1]+((t[i+1]*20091)>>16)+((t[i+3]*35468)>>16)
      o[i]=(a+d+4)>>3
      o[i+1]=(b+cc+4)>>3
      o[i+2]=(b-cc+4)>>3
      o[i+3]=(a-d+4)>>3
      i += 4
   }
   o
}

;; Inverse 4x4 Walsh-Hadamard transform for the optional Y2 DC coefficients.
fn _iwht(list c) list {
   def t=_zeros(16)
   def o=_zeros(16)
   mut x=0
   while x<4 {
      def a=c[x]+c[12+x]
      def b=c[4+x]+c[8+x]
      def cc=c[4+x]-c[8+x]
      def d=c[x]-c[12+x]
      t[x]=a+b
      t[4+x]=cc+d
      t[8+x]=a-b
      t[12+x]=d-cc
      x+=1
   }
   mut y=0
   while y<4 {
      def i=y*4
      def a=t[i]+t[i+3]
      def b=t[i+1]+t[i+2]
      def cc=t[i+1]-t[i+2]
      def d=t[i]-t[i+3]
      o[i]=(a+b+3)>>3
      o[i+1]=(cc+d+3)>>3
      o[i+2]=(a-b+3)>>3
      o[i+3]=(d-cc+3)>>3
      y+=1
   }
   o
}
fn _predict(list p,int stride,int x,int y,int n,int mode,bool small) bool {
   mut sum = 0
   mut i = 0
   while i < n {
      if y > 0 { sum += p[(y-1)*stride+x+i] }
      elif small { sum += 127 }
      if x > 0 { sum += p[(y+i)*stride+x-1] }
      elif small { sum += 129 }
      i += 1
   }
   mut dc = 128
   if small || (x>0 && y>0) { dc = (sum+n)/(2*n) }
   elif x>0 || y>0 { dc = (sum+(n>>1))/n }
   mut corner = 127
   if y>0 {
      corner = 129
      if x>0 { corner=p[(y-1)*stride+x-1] }
   }
   if mode > 3 { return false }
   mut j = 0
   while j < n {
      mut k = 0
      while k < n {
         mut a = 127
         mut b = 129
         if y>0 { a=p[(y-1)*stride+x+k] }
         if x>0 { b=p[(y+j)*stride+x-1] }
         mut v = dc
         if mode == 1 { v = _clip(a+b-corner,255) }
         elif mode == 2 { v=a }
         elif mode == 3 { v=b }
         p[(y+j)*stride+x+k]=v
         k += 1
      }
      j += 1
   }
   true
}
fn _add(list p,int stride,int x,int y,list c) {
   def r=_idct(c)
   mut i=0
   while i<16 {
      def j=(y+(i>>2))*stride+x+(i&3)
      p[j]=_clip(p[j]+r[i],255)
      i+=1
   }
}

fn _abs(int v) int {
   if v<0 { return -v }
   v
}
fn _sat8(int v) int { _clip(v+128,255)-128 }
;; VP8 deblocking after the full frame has been reconstructed (RFC 6386,
;; section 15). `at` is the first pixel on the far side of the block edge.
fn _filter_segment(list pixels,int at,int step,int edge,int interior,int hev,bool simple,bool mb) {
   def p0=int(pixels[at-step])
   def p1=int(pixels[at-2*step])
   def q0=int(pixels[at])
   def q1=int(pixels[at+step])
   if 2*_abs(p0-q0)+(_abs(p1-q1)>>1)>edge { return }
   if !simple {
      def p2=int(pixels[at-3*step])
      def p3=int(pixels[at-4*step])
      def q2=int(pixels[at+2*step])
      def q3=int(pixels[at+3*step])
      if _abs(p3-p2)>interior || _abs(p2-p1)>interior || _abs(p1-p0)>interior ||
         _abs(q3-q2)>interior || _abs(q2-q1)>interior || _abs(q1-q0)>interior { return }
      if _abs(p1-p0)<=hev && _abs(q1-q0)<=hev && mb {
         def a=_sat8(_sat8(p1-q1)+3*(q0-p0))
         def d0=(27*a+63)>>7
         def d1=(18*a+63)>>7
         def d2=(9*a+63)>>7
         pixels[at-step]=_clip(p0+d0,255)
         pixels[at]=_clip(q0-d0,255)
         pixels[at-2*step]=_clip(p1+d1,255)
         pixels[at+step]=_clip(q1-d1,255)
         pixels[at-3*step]=_clip(p2+d2,255)
         pixels[at+2*step]=_clip(q2-d2,255)
         return
      }
   }
   mut outer=true
   if !simple && _abs(p1-p0)<=hev && _abs(q1-q0)<=hev { outer=false }
   mut a=3*(q0-p0)
   if outer { a+=_sat8(p1-q1) }
   a=_sat8(a)
   def f0=_sat8(a+4)>>3
   def f1=_sat8(a+3)>>3
   pixels[at-step]=_clip(p0+f1,255)
   pixels[at]=_clip(q0-f0,255)
   if !outer {
      def d=(f0+1)>>1
      pixels[at-2*step]=_clip(p1+d,255)
      pixels[at+step]=_clip(q1-d,255)
   }
}

;; Block geometry and filter ordering are shared by the luma and the two
;; chroma planes. Skip inner edges for undistorted 16x16 prediction blocks.
fn _filter_frame_plane(list pixels,int stride,int mbw,int mbh,int block,list levels,int sharp,bool simple,list inner) {
   mut my=0
   while my<mbh {
      mut mx=0
      while mx<mbw {
         def mbid=my*mbw+mx
         def level=int(levels[mbid])
         if level>0 {
            mut int interior=level
            if sharp>0 {
               if sharp>4 { interior=interior>>2 } else { interior=interior>>1 }
               if interior>9-sharp { interior=9-sharp }
            }
            if interior<1 { interior=1 }
            def edge=level*2+interior
            mut hev=0
            if level>=15 { hev=1 }
            if level>=40 { hev=2 }
            def at=(my*block)*stride+mx*block
            def has_inner=inner[mbid]
            if mx>0 {
               mut j=0
               while j<block {
                  _filter_segment(pixels,at+j*stride,1,edge+4,interior,hev,simple,true)
                  j+=1
               }
            }
            if has_inner {
               mut sub=4
               while sub<block {
                  mut j=0
                  while j<block {
                     _filter_segment(pixels,at+j*stride+sub,1,edge,interior,hev,simple,false)
                     j+=1
                  }
                  sub+=4
               }
            }
            if my>0 {
               mut j=0
               while j<block {
                  _filter_segment(pixels,at+j,stride,edge+4,interior,hev,simple,true)
                  j+=1
               }
            }
            if has_inner {
               mut sub=4
               while sub<block {
                  mut j=0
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
fn _chroma(list p,int stride,int w,int h,int x,int y) int {
   def cx=x>>1
   def cy=y>>1
   mut nx=cx-1
   mut ny=cy-1
   if x&1 { nx=cx+1 }
   if y&1 { ny=cy+1 }
   nx=_clip(nx,(w-1)>>1)
   ny=_clip(ny,(h-1)>>1)
   def int a=int(p[cy*stride+cx])
   def int b=int(p[cy*stride+nx])
   def int c=int(p[ny*stride+cx])
   def int d=int(p[ny*stride+nx])
   (9*a+3*b+3*c+d+8)>>4
}

fn _avg2(int a,int b) int { (a+b+1)>>1 }
fn _avg3(int a,int b,int c) int { (a+2*b+c+2)>>2 }

;; Predict the ten intra 4x4 VP8 luma modes using the previously reconstructed
;; pixels of this frame. For the right-edge subblocks of a macroblock, the
;; extra top-right predictors come from the row above that macroblock.
fn _predict4(list p,int stride,int mbwidth,int x,int y,int mode) bool {
   if mode<0 || mode>9 { return false }
   def a=_zeros(8)
   def l=_zeros(4)
   mut int corner=127
   if y>0 && x>0 { corner=int(p[(y-1)*stride+x-1]) }
   elif y>0 { corner=129 }
   mut k=0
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
            v=int(p[yy*stride+xx])
         }
      }
      a[k]=v
      k+=1
   }
   k=0
   while k<4 {
      if x>0 { l[k]=int(p[(y+k)*stride+x-1]) }
      else { l[k]=129 }
      k+=1
   }
   def e=[l[3],l[2],l[1],l[0],corner,a[0],a[1],a[2],a[3]]
   def b=_zeros(16)
   if mode==0 {
      mut total=4
      k=0
      while k<4 { total+=int(a[k])+int(l[k]) k+=1 }
      k=0
      while k<16 { b[k]=total>>3 k+=1 }
   } elif mode==1 {
      mut row=0
      while row<4 {
         mut col=0
         while col<4 {
            b[row*4+col]=_clip(int(l[row])+int(a[col])-corner,255)
            col+=1
         }
         row+=1
      }
   } elif mode==2 {
      k=0
      while k<4 {
         def v=_avg3(k==0?corner:int(a[k-1]),int(a[k]),int(a[k+1]))
         b[k]=v b[4+k]=v b[8+k]=v b[12+k]=v
         k+=1
      }
   } elif mode==3 {
      k=0
      while k<4 {
         def v=_avg3(k==0?corner:int(l[k-1]),int(l[k]),int(l[k==3?3:k+1]))
         b[k*4]=v b[k*4+1]=v b[k*4+2]=v b[k*4+3]=v
         k+=1
      }
   } elif mode==4 {
      mut row=0
      while row<4 {
         mut col=0
         while col<4 {
            def d=row+col+1
            b[row*4+col]=d==7?_avg3(int(a[6]),int(a[7]),int(a[7])):_avg3(int(a[d-1]),int(a[d]),int(a[d+1]))
            col+=1
         }
         row+=1
      }
   } elif mode==5 {
      mut row=0
      while row<4 {
         mut col=0
         while col<4 {
            def d=4-row+col
            b[row*4+col]=_avg3(int(e[d-1]),int(e[d]),int(e[d+1]))
            col+=1
         }
         row+=1
      }
   } elif mode==6 {
      b[12]=_avg3(e[1],e[2],e[3])
      b[8]=_avg3(e[2],e[3],e[4])
      b[13]=_avg3(e[3],e[4],e[5]) b[4]=b[13]
      b[9]=_avg2(e[4],e[5]) b[0]=b[9]
      b[14]=_avg3(e[4],e[5],e[6]) b[5]=b[14]
      b[10]=_avg2(e[5],e[6]) b[1]=b[10]
      b[15]=_avg3(e[5],e[6],e[7]) b[6]=b[15]
      b[11]=_avg2(e[6],e[7]) b[2]=b[11]
      b[7]=_avg3(e[6],e[7],e[8])
      b[3]=_avg2(e[7],e[8])
   } elif mode==7 {
      b[0]=_avg2(a[0],a[1])
      b[4]=_avg3(a[0],a[1],a[2])
      b[8]=_avg2(a[1],a[2]) b[1]=b[8]
      b[5]=_avg3(a[1],a[2],a[3]) b[12]=b[5]
      b[9]=_avg2(a[2],a[3]) b[2]=b[9]
      b[13]=_avg3(a[2],a[3],a[4]) b[6]=b[13]
      b[10]=_avg2(a[3],a[4]) b[3]=b[10]
      b[14]=_avg3(a[3],a[4],a[5]) b[7]=b[14]
      b[11]=_avg3(a[4],a[5],a[6])
      b[15]=_avg3(a[5],a[6],a[7])
   } elif mode==8 {
      b[12]=_avg2(e[0],e[1])
      b[13]=_avg3(e[0],e[1],e[2])
      b[8]=_avg2(e[1],e[2]) b[14]=b[8]
      b[9]=_avg3(e[1],e[2],e[3]) b[15]=b[9]
      b[10]=_avg2(e[2],e[3]) b[4]=b[10]
      b[11]=_avg3(e[2],e[3],e[4]) b[5]=b[11]
      b[6]=_avg2(e[3],e[4]) b[0]=b[6]
      b[7]=_avg3(e[3],e[4],e[5]) b[1]=b[7]
      b[2]=_avg3(e[4],e[5],e[6])
      b[3]=_avg3(e[5],e[6],e[7])
   } else {
      b[0]=_avg2(l[0],l[1])
      b[1]=_avg3(l[0],l[1],l[2])
      b[2]=_avg2(l[1],l[2]) b[4]=b[2]
      b[3]=_avg3(l[1],l[2],l[3]) b[5]=b[3]
      b[6]=_avg2(l[2],l[3]) b[8]=b[6]
      b[7]=_avg3(l[2],l[3],l[3]) b[9]=b[7]
      k=10
      while k<16 { b[k]=l[3] k+=1 }
   }
   k=0
   while k<16 {
      p[(y+(k>>2))*stride+x+(k&3)]=b[k]
      k+=1
   }
   true
}

;; Reconstruct a keyframe across multiple macroblocks. The mode partition is
;; shared by all macroblocks; coefficient partitions alternate by MB row.
fn _decode_multi(str data,int offset,int size,int w,int h,int tag) any {
   def end=offset+size
   def tokenpos=offset+10+(tag>>5)
   if tokenpos<offset+12 || tokenpos+2>end { return 0 }
   def b=_reader(data,offset+10,tokenpos)
   if _bit(data,b,128) || _bit(data,b,128) { return 0 }
   def segmentation=_bit(data,b,128)
   mut int update_map=0
   mut int absolute=0
   def segment_quant=_zeros(4)
   def segment_filter=_zeros(4)
   mut segment_prob=[255,255,255]
   if segmentation {
      update_map=_bit(data,b,128)
      if _bit(data,b,128) {
         absolute=_bit(data,b,128)
         mut i=0
         while i<4 { segment_quant[i]=_signed(data,b,7) i+=1 }
         i=0
         while i<4 { segment_filter[i]=_signed(data,b,6) i+=1 }
      }
      if update_map {
         mut i=0
         while i<3 {
            if _bit(data,b,128) { segment_prob[i]=_uint(data,b,8) }
            i+=1
         }
      }
   }
   def simple=_bit(data,b,128)
   def filter=_uint(data,b,6)
   def sharp=_uint(data,b,3)
   def loop_filter_delta=_bit(data,b,128)
   def ref_deltas=_zeros(4)
   def mode_deltas=_zeros(4)
   if loop_filter_delta && _bit(data,b,128) {
      mut i=0
      while i<4 { ref_deltas[i]=_signed(data,b,6) i+=1 }
      i=0
      while i<4 { mode_deltas[i]=_signed(data,b,6) i+=1 }
   }
   def n_parts=1<<_uint(data,b,2)
   def q=_uint(data,b,7)
   def yd=_signed(data,b,4)
   def y2d=_signed(data,b,4)
   def y2a=_signed(data,b,4)
   def uvd=_signed(data,b,4)
   def uva=_signed(data,b,4)
   _bit(data,b,128)  ;; refresh entropy probabilities
   mut probs=[]
   mut i=0
   while i<1056 {
      mut int p=int(_default_coeff_probs[i])
      if _bit(data,b,int(_coeff_update_probs[i])) { p=_uint(data,b,8) }
      probs.append(p)
      i+=1
   }
   def has_skip=_bit(data,b,128)
   mut skip_prob=0
   if has_skip { skip_prob=_uint(data,b,8) }
   if b[5] { return 0 }

   def part_table_end=tokenpos+3*(n_parts-1)
   if part_table_end>end-2 { return 0 }
   mut readers=[]
   mut ptr=part_table_end
   i=0
   while i<n_parts {
      mut part_end=end
      if i<n_parts-1 {
         def pos=tokenpos+3*i
         def len=load8(data,pos)|(load8(data,pos+1)<<8)|(load8(data,pos+2)<<16)
         if len<2 || len>end-ptr { return 0 }
         part_end=ptr+len
      }
      if part_end-ptr<2 { return 0 }
      readers.append(_reader(data,ptr,part_end))
      ptr=part_end
      i+=1
   }

   def mbw=(w+15)>>4
   def mbh=(h+15)>>4
   if mbw*mbh>65536 { return 0 }
   def stride=mbw*16
   def chroma_stride=mbw*8
   def y=_zeros(stride*mbh*16)
   def u=_zeros(chroma_stride*mbh*8)
   def v=_zeros(chroma_stride*mbh*8)
   def bw=mbw*4
   def cw=mbw*2
   def modes=_zeros(bw*mbh*4)
   def nz_y=_zeros(bw*mbh*4)
   def nz_u=_zeros(cw*mbh*2)
   def nz_v=_zeros(cw*mbh*2)
   def nz_y2=_zeros(mbw*mbh)
   def filter_inner=_zeros(mbw*mbh)
   def filter_levels=_zeros(mbw*mbh)
   mut my=0
   while my<mbh {
      def list t=readers[my%n_parts]
      mut mx=0
      while mx<mbw {
         mut segment=0
         if segmentation && update_map {
            segment=_read_tree(data,b,_segment_tree,segment_prob,0,0)
         }
         if segment<0 || segment>3 { return 0 }
         mut q_mb=q
         mut lf_mb=filter
         if segmentation {
            if absolute {
               q_mb=int(segment_quant[segment])
               lf_mb=int(segment_filter[segment])
            } else {
               q_mb+=int(segment_quant[segment])
               lf_mb+=int(segment_filter[segment])
            }
         }
         q_mb=_clip(q_mb,127)
         def dc_y=int(_dc_qlookup[_clip(q_mb+yd,127)])
         def ac_y=int(_ac_qlookup[q_mb])
         def dc_y2=int(_dc_qlookup[_clip(q_mb+y2d,127)])*2
         mut ac_y2=int(_ac_qlookup[_clip(q_mb+y2a,127)])*155/100
         if ac_y2<8 { ac_y2=8 }
         mut dc_uv=int(_dc_qlookup[_clip(q_mb+uvd,127)])
         if dc_uv>132 { dc_uv=132 }
         def ac_uv=int(_ac_qlookup[_clip(q_mb+uva,127)])
         mut skip=0
         if has_skip { skip=_bit(data,b,skip_prob) }
         def ym=_read_tree(data,b,_ytree,_yp,0,0)
         if loop_filter_delta {
            lf_mb+=int(ref_deltas[0])
            if ym==4 { lf_mb+=int(mode_deltas[0]) }
         }
         def y2id=my*mbw+mx
         filter_levels[y2id]=_clip(lf_mb,63)
         mut bm=_zeros(16)
         if ym==4 {
            i=0
            while i<16 {
               def xx=mx*4+(i&3)
               def yy=my*4+(i>>2)
               def at=yy*bw+xx
               mut a=0
               mut l=0
               if yy>0 { a=int(modes[at-bw]) }
               if xx>0 { l=int(modes[at-1]) }
               def mode=_read_tree(data,b,_btree,_kf_bmode_prob,(a*10+l)*9,0)
               if mode<0 || mode>9 { return 0 }
               bm[i]=mode
               modes[at]=mode
               i+=1
            }
         } else {
            if ym<0 || ym>3 { return 0 }
            mut mode=0
            if ym==1 { mode=2 }
            elif ym==2 { mode=3 }
            elif ym==3 { mode=1 }
            i=0
            while i<16 {
               bm[i]=mode
               modes[(my*4+(i>>2))*bw+mx*4+(i&3)]=mode
               i+=1
            }
         }
         def uv=_read_tree(data,b,_utree,_up,0,0)
         if uv<0 || uv>3 || b[5] { return 0 }
         mut filter_this=0
         if ym==4 { filter_this=1 }
         def cy2=(mx>0?int(nz_y2[y2id-1]):0)+(my>0?int(nz_y2[y2id-mbw]):0)
         mut y2=_zeros(16)
         if ym!=4 {
            if !skip { y2=_coeff(data,t,probs,1,cy2,0,dc_y2,ac_y2) }
            nz_y2[y2id]=_nonzero(y2)
            if nz_y2[y2id] { filter_this=1 }
         }
         def dc_blocks=_iwht(y2)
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
            def ctx=(xx>0?int(nz_y[at-1]):0)+(yy>0?int(nz_y[at-bw]):0)
            mut c=_zeros(16)
            if !skip {
               c=_coeff(data,t,probs,ym==4?3:0,ctx,ym==4?0:1,dc_y,ac_y)
            }
            nz_y[at]=_nonzero(c)
            if nz_y[at] { filter_this=1 }
            if ym!=4 { c[0]=dc_blocks[i] }
            def x=mx*16+(i&3)*4
            def yy_pix=my*16+(i>>2)*4
            if ym==4 && !_predict4(y,stride,mbw,x,yy_pix,int(bm[i])) { return 0 }
            _add(y,stride,x,yy_pix,c)
            i+=1
         }
         mut uv_prediction=uv
         if uv==1 { uv_prediction=2 }
         elif uv==2 { uv_prediction=3 }
         elif uv==3 { uv_prediction=1 }
         if !_predict(u,chroma_stride,mx*8,my*8,8,uv_prediction,false) || !_predict(v,chroma_stride,mx*8,my*8,8,uv_prediction,false) { return 0 }
         mut plane=0
         while plane<2 {
            def buf=plane==0?u:v
            def marks=plane==0?nz_u:nz_v
            mut j=0
            while j<4 {
               def xx=mx*2+(j&1)
               def yy=my*2+(j>>1)
               def at=yy*cw+xx
               def ctx=(xx>0?int(marks[at-1]):0)+(yy>0?int(marks[at-cw]):0)
               mut c=_zeros(16)
               if !skip { c=_coeff(data,t,probs,2,ctx,0,dc_uv,ac_uv) }
               marks[at]=_nonzero(c)
               if marks[at] { filter_this=1 }
               _add(buf,chroma_stride,mx*8+(j&1)*4,my*8+(j>>1)*4,c)
               j+=1
            }
            plane+=1
         }
         if t[5] { return 0 }
         filter_inner[y2id]=filter_this
         mx+=1
      }
      my+=1
   }
   if b[5] { return 0 }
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
      def cy=int(y[yy*stride+x])-16
      def cu=_chroma(u,chroma_stride,w,h,x,yy)-128
      def cv=_chroma(v,chroma_stride,w,h,x,yy)-128
      store8(raw,_clip((298*cy+409*cv+128)>>8,255),i*4)
      store8(raw,_clip((298*cy-100*cu-208*cv+128)>>8,255),i*4+1)
      store8(raw,_clip((298*cy+516*cu+128)>>8,255),i*4+2)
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

fn encode(any img, list coeff_update_probs) any {
   "Encodes a restricted neutral-gray VP8 keyframe. This initial baseline emits one macroblock with zero residual coefficients."
   if !is_dict(img) { return 0 }
   def w = int(img.get("width",0))
   def h = int(img.get("height",0))
   def ch = int(img.get("channels",0))
   def any pixels = img.get("data",0)
   if w < 1 || h < 1 || w > 16 || h > 16 || (ch != 3 && ch != 4) ||
      !is_str(pixels) || pixels.len != w*h*ch { return 0 }
   if coeff_update_probs.len != 1056 { return 0 }
   mut i = 0
   while i < w*h {
      if load8(pixels,i*ch) != 130 || load8(pixels,i*ch+1) != 130 ||
         load8(pixels,i*ch+2) != 130 || (ch == 4 && load8(pixels,i*4+3) != 255) { return 0 }
      i += 1
   }
   def first = zalloc(4096)
   if !first { return 0 }
   mut s = [255,0,24,0]
   ;; Keyframe color space/clamping, segmentation, simple filter, no loop
   ;; filter deltas, one token partition, qindex zero, no quantizer deltas.
   _bool(first,s,128,0)
   _bool(first,s,128,0)
   _bool(first,s,128,0)
   _bool(first,s,128,1)
   _literal(first,s,0,6)
   _literal(first,s,0,3)
   _bool(first,s,128,0)
   _literal(first,s,0,2)
   _literal(first,s,0,7)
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
   _bool(first,s,128,1) ;; mb_no_coeff_skip
   _literal(first,s,128,8) ;; prob_skip_false
   _bool(first,s,128,1) ;; skip this macroblock's coefficients
   ;; DC_PRED in the keyframe luma tree: right, left, left.
   _bool(first,s,145,1)
   _bool(first,s,156,0)
   _bool(first,s,163,0)
   ;; DC_PRED in the chroma tree.
   _bool(first,s,142,0)
   def coded_first_size = _flush(first,s)
   if coded_first_size < 2 || coded_first_size > 0x7ffff { free(first) return 0 }
   ;; Keep the initial mode and token partitions at the conservative minimum
   ;; used by deployed decoders, including their boolean-decoder lookahead.
   def first_size = coded_first_size < 10 ? 10 : coded_first_size
   def token_size = 4
   def chunk_size = 10 + first_size + token_size
   def total = 20 + chunk_size + (chunk_size & 1)
   def out = malloc(total+32)
   if !out { free(first) return 0 }
   memset(out,0,total+32)
   ;; RIFF/WEBP/VP8 chunk.
   store8(out,82,0) store8(out,73,1) store8(out,70,2) store8(out,70,3)
   def riff_size = total-8
   store8(out,riff_size&255,4) store8(out,(riff_size>>8)&255,5)
   store8(out,(riff_size>>16)&255,6) store8(out,(riff_size>>24)&255,7)
   store8(out,87,8) store8(out,69,9) store8(out,66,10) store8(out,80,11)
   store8(out,86,12) store8(out,80,13) store8(out,56,14) store8(out,32,15)
   store8(out,chunk_size&255,16) store8(out,(chunk_size>>8)&255,17)
   store8(out,(chunk_size>>16)&255,18) store8(out,(chunk_size>>24)&255,19)
   def tag = (first_size<<5)|0x10
   store8(out,tag&255,20) store8(out,(tag>>8)&255,21) store8(out,(tag>>16)&255,22)
   store8(out,157,23) store8(out,1,24) store8(out,42,25)
   store8(out,w&255,26) store8(out,(w>>8)&63,27)
   store8(out,h&255,28) store8(out,(h>>8)&63,29)
   mut k = 0
   while k < coded_first_size { store8(out,load8(first,k),30+k) k += 1 }
   ;; Remaining mode-partition and token-partition lookahead bytes are zero.
   if chunk_size & 1 { store8(out,0,32+first_size) }
   def str result = init_str(out,total)
   free(first)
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
;; A tree is the raw canonical_ptr block: [single, max_len] header, then per
;; length i64 counts/first/bases/offsets (16 each), then i32 symbols. Code
;; bits arrive most-significant first. Every block is recorded in _l_trees
;; and released when decode_lossless returns.
def _L_COUNTS = 16
def _L_FIRST = 144
def _L_OFFSETS = 400
def _L_SYMBOLS = 528
mut ptr _l_trees = 0
mut int _l_tree_count = 0
mut int _l_tree_cap = 0

fn _l_keep_tree(ptr t) bool {
   if _l_tree_count == _l_tree_cap {
      def cap = _l_tree_cap < 16 ? 16 : _l_tree_cap * 2
      def grown = zalloc(cap * 8)
      if !grown { return false }
      if _l_trees {
         memcpy(grown, _l_trees, _l_tree_count * 8)
         free(_l_trees)
      }
      _l_trees = grown
      _l_tree_cap = cap
   }
   store64(_l_trees, t, _l_tree_count * 8)
   _l_tree_count += 1
   true
}

fn _l_release_trees(int keep) {
   while _l_tree_count > keep {
      _l_tree_count -= 1
      free(load64(_l_trees, _l_tree_count * 8))
   }
}

;; A tree must be non-empty, a lone symbol must have code length 1 (it then
;; reads zero bits), and any other tree must fill its code space exactly.
fn _tree(ptr lengths, int n) ptr {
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
   def any rec = huffman.canonical_ptr(lengths, n, 15, false, true, true)
   if !rec { return 0 }
   def ptr t = rec[0]
   if !_l_keep_tree(t) {
      free(t)
      return 0
   }
   t
}

fn _symbol(list s, ptr t) int {
   if !t {
      s[3] = true
      return 0
   }
   def single = load64(t, 0)
   if single >= 0 { return single }
   def max_len = load64(t, 8)
   mut code = 0
   mut k = 1
   while k <= max_len {
      code = (code << 1) | _bits(s, 1)
      if s[3] { return 0 }
      def d = code - load64(t, _L_FIRST + k * 8)
      if d >= 0 && d < load64(t, _L_COUNTS + k * 8) {
         return load32(t, _L_SYMBOLS + (load64(t, _L_OFFSETS + k * 8) + d) * 4)
      }
      k += 1
   }
   s[3] = true
   0
}

fn _l_read_tree(list s, int n) ptr {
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
   ;; Five tree pointers per group (green, red, blue, alpha, distance), kept
   ;; in a raw block: tree handles must not round-trip through list slots.
   def ptr trees = zalloc(groups * 40)
   if !trees { return 0 }
   defer { free(trees) }
   mut i = 0
   while i < groups {
      def ptr g = _l_read_tree(s, 280 + cn)
      def ptr r = _l_read_tree(s, 256)
      def ptr b = _l_read_tree(s, 256)
      def ptr a = _l_read_tree(s, 256)
      def ptr d = _l_read_tree(s, 40)
      if !g || !r || !b || !a || !d || s[3] { return 0 }
      store64(trees, g, i * 40)
      store64(trees, r, i * 40 + 8)
      store64(trees, b, i * 40 + 16)
      store64(trees, a, i * 40 + 24)
      store64(trees, d, i * 40 + 32)
      i += 1
   }
   def out = malloc(w * h * 4 + 32)
   if !out { return 0 }
   i = 0
   while i < w * h && !s[3] {
      mut group = 0
      if meta { group = (load32(meta, (((i / w) >> mb) * mw + ((i % w) >> mb)) * 4) >> 8) & 65535 }
      def int tg = group * 40
      def g = _symbol(s, load64(trees, tg))
      mut p = 0
      mut run = 1
      mut distance = 0
      if g < 256 {
         def r = _symbol(s, load64(trees, tg + 8))
         def b = _symbol(s, load64(trees, tg + 16))
         def a = _symbol(s, load64(trees, tg + 24))
         p = (a << 24) | (r << 16) | (g << 8) | b
      } elif g < 280 {
         run = _prefix(s, g - 256)
         def dc = _symbol(s, load64(trees, tg + 32))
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
   def tree_mark = _l_tree_count
   defer { _l_release_trees(tree_mark) }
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
