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

;; ------------------------------------------------------------- VP8 lossy ----
;; Keyframe decoder on raw byte buffers. Every step follows libwebp's decode
;; path (bit reader, token contexts, border samples, predictors, transforms,
;; loop filter, fancy upsampler and fixed-point YUV->RGB), so the RGBA output
;; matches WebPDecodeRGBA byte for byte.
;; Constant tables, copied into one raw block on first use:
;; [0,1056) default coefficient probabilities, [1056,2112) update
;; probabilities, [2112,3012) 4x4 mode probabilities [above][left][9],
;; [3012,3268) DC/AC dequantizers (i16 pairs), [3268,3285) bands (17 with the
;; sentinel), [3285,3301) zigzag, [3301,3334) cat3..cat6 probabilities with
;; zero terminators, [3334,3352) 4x4 mode tree.
mut ptr _vt = 0
def _VT_COEFF = 0
def _VT_UPDATE = 1056
def _VT_BMODE = 2112
def _VT_DC = 3012
def _VT_AC = 3268
def _VT_BANDS = 3524
def _VT_ZIGZAG = 3541
def _VT_CATS = 3557
def _VT_BTREE = 3590
def _VT_SIZE = 3616

fn _vt_init() ptr {
   if _vt { return _vt }
   def ptr t = zalloc(_VT_SIZE)
   if !t { return 0 }
   def list coeff = _default_coeff_probs
   def list update = _coeff_update_probs
   def list bmode = _kf_bmode_prob
   def list dc = _dc_qlookup
   def list ac = _ac_qlookup
   mut i = 0
   while i < 1056 {
      store8(t, int(coeff[i]), _VT_COEFF + i)
      store8(t, int(update[i]), _VT_UPDATE + i)
      i += 1
   }
   i = 0
   while i < 900 {
      store8(t, int(bmode[i]), _VT_BMODE + i)
      i += 1
   }
   i = 0
   while i < 128 {
      store16(t, int(dc[i]), _VT_DC + i * 2)
      store16(t, int(ac[i]), _VT_AC + i * 2)
      i += 1
   }
   def bands = [0, 1, 2, 3, 6, 4, 5, 6, 6, 6, 6, 6, 6, 6, 6, 7, 0]
   i = 0
   while i < 17 {
      store8(t, int(bands[i]), _VT_BANDS + i)
      i += 1
   }
   def zigzag = [0, 1, 4, 8, 5, 2, 3, 6, 9, 12, 13, 10, 7, 11, 14, 15]
   i = 0
   while i < 16 {
      store8(t, int(zigzag[i]), _VT_ZIGZAG + i)
      i += 1
   }
   ;; cat3 at +0, cat4 at +4, cat5 at +9, cat6 at +15, each zero terminated.
   def cats = [173, 148, 140, 0, 176, 155, 140, 135, 0, 180, 157, 141, 134, 130, 0,
      254, 254, 243, 230, 196, 177, 153, 140, 133, 130, 129, 0]
   i = 0
   while i < 27 {
      store8(t, int(cats[i]), _VT_CATS + i)
      i += 1
   }
   ;; RFC 6386 bmode_tree; leaves are stored as 128 + mode.
   def tree = [128, 2, 129, 4, 130, 6, 8, 12, 131, 10, 133, 134, 132, 14, 135, 16, 136, 137]
   i = 0
   while i < 18 {
      store8(t, int(tree[i]), _VT_BTREE + i)
      i += 1
   }
   _vt = t
   t
}

;; Boolean decoder state: [value, range - 1, bits, pos, end, eof, input]
;; (i64 each); the input address is cached so byte reads skip str checks.
fn _br_init(ptr br, str d, int start, int end) {
   store64(br, d, 48)
   store64(br, 0, 0)
   store64(br, 254, 8)
   store64(br, -8, 16)
   store64(br, start, 24)
   store64(br, end, 32)
   store64(br, 0, 40)
}

fn _br_load(ptr br) {
   def int pos = load64(br, 24)
   if pos < load64(br, 32) {
      def ptr base = load64(br, 48)
      store64(br, (load64(br, 0) << 8) | load8(base, pos), 0)
      store64(br, pos + 1, 24)
      store64(br, load64(br, 16) + 8, 16)
   } elif load64(br, 40) == 0 {
      store64(br, load64(br, 0) << 8, 0)
      store64(br, load64(br, 16) + 8, 16)
      store64(br, 1, 40)
   } else {
      store64(br, 0, 16)
   }
}

fn _br_bit(ptr br, int prob) int {
   if load64(br, 16) < 0 { _br_load(br) }
   def int pos = load64(br, 16)
   mut int range = load64(br, 8)
   def split = (range * prob) >> 8
   mut bit = 0
   if (load64(br, 0) >> pos) > split {
      range = range - split
      store64(br, load64(br, 0) - ((split + 1) << pos), 0)
      bit = 1
   } else {
      range = split + 1
   }
   mut shift = 0
   while range < 128 {
      range = range << 1
      shift += 1
   }
   store64(br, range - 1, 8)
   store64(br, pos - shift, 16)
   bit
}

fn _br_value(ptr br, int n) int {
   mut v = 0
   mut k = n
   while k > 0 {
      k -= 1
      v = v | (_br_bit(br, 128) << k)
   }
   v
}

fn _br_signed_value(ptr br, int n) int {
   def v = _br_value(br, n)
   _br_bit(br, 128) ? -v : v
}

;; libwebp's VP8GetSigned: a prob-128 read with a fixed one-bit renormalize.
fn _br_sign(ptr br, int v) int {
   if load64(br, 16) < 0 { _br_load(br) }
   def int pos = load64(br, 16)
   def int range = load64(br, 8)
   def split = range >> 1
   store64(br, pos - 1, 16)
   if (load64(br, 0) >> pos) > split {
      store64(br, (range - 1) | 1, 8)
      store64(br, load64(br, 0) - ((split + 1) << pos), 0)
      return -v
   }
   store64(br, range | 1, 8)
   v
}

fn _i16(int v) int { ((v & 0xffff) ^ 0x8000) - 0x8000 }

fn _cf(ptr c, int i) int { _i16(load32(c, i * 4)) }

fn _large_value(ptr br, ptr probs, int p) int {
   def ptr vt = _vt
   if _br_bit(br, load8(probs, p + 3)) == 0 {
      if _br_bit(br, load8(probs, p + 4)) == 0 { return 2 }
      return 3 + _br_bit(br, load8(probs, p + 5))
   }
   if _br_bit(br, load8(probs, p + 6)) == 0 {
      if _br_bit(br, load8(probs, p + 7)) == 0 { return 5 + _br_bit(br, 159) }
      def hi = 7 + 2 * _br_bit(br, 165)
      return hi + _br_bit(br, 145)
   }
   def bit1 = _br_bit(br, load8(probs, p + 8))
   def bit0 = _br_bit(br, load8(probs, p + 9 + bit1))
   def cat = 2 * bit1 + bit0
   mut tab = _VT_CATS + (cat == 0 ? 0 : cat == 1 ? 4 : cat == 2 ? 9 : 15)
   mut v = 0
   while load8(vt, tab) != 0 {
      v = v + v + _br_bit(br, load8(vt, tab))
      tab += 1
   }
   v + 3 + (8 << cat)
}

;; Decodes one block's tokens into out[zigzag[n]] (i16 in i32 slots) and
;; returns the position after the last decoded coefficient.
fn _coeffs(ptr br, ptr probs, int type, int ctx, int dq_dc, int dq_ac, int first, ptr out) int {
   def ptr vt = _vt
   def base = type * 264
   mut n = first
   mut p = base + load8(vt, _VT_BANDS + n) * 33 + ctx * 11
   while n < 16 {
      if _br_bit(br, load8(probs, p)) == 0 { return n }
      while _br_bit(br, load8(probs, p + 1)) == 0 {
         n += 1
         if n == 16 { return 16 }
         p = base + load8(vt, _VT_BANDS + n) * 33
      }
      mut v = 1
      mut next_ctx = 1
      if _br_bit(br, load8(probs, p + 2)) != 0 {
         v = _large_value(br, probs, p)
         next_ctx = 2
      }
      def q = n > 0 ? dq_ac : dq_dc
      store32(out, _i16(_br_sign(br, v) * q), load8(vt, _VT_ZIGZAG + n) * 4)
      p = base + load8(vt, _VT_BANDS + n + 1) * 33 + next_ctx * 11
      n += 1
   }
   16
}

fn _nz_code(int bits, int nz, bool dc_nz) int {
   (bits << 2) | (nz > 3 ? 3 : nz > 1 ? 2 : (dc_nz ? 1 : 0))
}

fn _clamp8(int v) int { v < 0 ? 0 : v > 255 ? 255 : v }

;; ------------------------------------------------------------- transforms ----
fn _mul1(int a) int { ((a * 20091) >> 16) + a }

fn _mul2(int a) int { (a * 35468) >> 16 }

fn _idct_add(ptr c, int ci, ptr dst, int at) {
   ;; Vertical pass per column i, kept in t<i><k> (libwebp TransformOne).
   def a0 = _cf(c, ci + 0) + _cf(c, ci + 8 + 0)
   def b0 = _cf(c, ci + 0) - _cf(c, ci + 8 + 0)
   def c0 = _mul2(_cf(c, ci + 4 + 0)) - _mul1(_cf(c, ci + 12 + 0))
   def d0 = _mul1(_cf(c, ci + 4 + 0)) + _mul2(_cf(c, ci + 12 + 0))
   def t00 = a0 + d0
   def t01 = b0 + c0
   def t02 = b0 - c0
   def t03 = a0 - d0
   def a1 = _cf(c, ci + 1) + _cf(c, ci + 8 + 1)
   def b1 = _cf(c, ci + 1) - _cf(c, ci + 8 + 1)
   def c1 = _mul2(_cf(c, ci + 4 + 1)) - _mul1(_cf(c, ci + 12 + 1))
   def d1 = _mul1(_cf(c, ci + 4 + 1)) + _mul2(_cf(c, ci + 12 + 1))
   def t10 = a1 + d1
   def t11 = b1 + c1
   def t12 = b1 - c1
   def t13 = a1 - d1
   def a2 = _cf(c, ci + 2) + _cf(c, ci + 8 + 2)
   def b2 = _cf(c, ci + 2) - _cf(c, ci + 8 + 2)
   def c2 = _mul2(_cf(c, ci + 4 + 2)) - _mul1(_cf(c, ci + 12 + 2))
   def d2 = _mul1(_cf(c, ci + 4 + 2)) + _mul2(_cf(c, ci + 12 + 2))
   def t20 = a2 + d2
   def t21 = b2 + c2
   def t22 = b2 - c2
   def t23 = a2 - d2
   def a3 = _cf(c, ci + 3) + _cf(c, ci + 8 + 3)
   def b3 = _cf(c, ci + 3) - _cf(c, ci + 8 + 3)
   def c3 = _mul2(_cf(c, ci + 4 + 3)) - _mul1(_cf(c, ci + 12 + 3))
   def d3 = _mul1(_cf(c, ci + 4 + 3)) + _mul2(_cf(c, ci + 12 + 3))
   def t30 = a3 + d3
   def t31 = b3 + c3
   def t32 = b3 - c3
   def t33 = a3 - d3
   _idct_row(dst, at, t00, t10, t20, t30)
   _idct_row(dst, at + 32, t01, t11, t21, t31)
   _idct_row(dst, at + 64, t02, t12, t22, t32)
   _idct_row(dst, at + 96, t03, t13, t23, t33)
}

;; Horizontal pass for one output row: inputs are the vertical outputs of
;; columns 0..3 at that row position.
fn _idct_row(ptr dst, int row, int v0, int v1, int v2, int v3) {
   def dc = v0 + 4
   def a = dc + v2
   def b = dc - v2
   def cc = _mul2(v1) - _mul1(v3)
   def dd = _mul1(v1) + _mul2(v3)
   store8(dst, _clamp8(load8(dst, row) + ((a + dd) >> 3)), row)
   store8(dst, _clamp8(load8(dst, row + 1) + ((b + cc) >> 3)), row + 1)
   store8(dst, _clamp8(load8(dst, row + 2) + ((b - cc) >> 3)), row + 2)
   store8(dst, _clamp8(load8(dst, row + 3) + ((a - dd) >> 3)), row + 3)
}

fn _i32(int v) int { ((v & 0xffffffff) ^ 0x80000000) - 0x80000000 }

;; Inverse Walsh-Hadamard of the Y2 block into the DC slot of each 4x4 block.
fn _iwht_into(ptr dc, ptr out) {
   def tmp = zalloc(64)
   mut i = 0
   while i < 4 {
      def a0 = _cf(dc, i) + _cf(dc, 12 + i)
      def a1 = _cf(dc, 4 + i) + _cf(dc, 8 + i)
      def a2 = _cf(dc, 4 + i) - _cf(dc, 8 + i)
      def a3 = _cf(dc, i) - _cf(dc, 12 + i)
      store32(tmp, a0 + a1, i * 4)
      store32(tmp, a0 - a1, (8 + i) * 4)
      store32(tmp, a3 + a2, (4 + i) * 4)
      store32(tmp, a3 - a2, (12 + i) * 4)
      i += 1
   }
   i = 0
   while i < 4 {
      def t0 = _i32(load32(tmp, (i * 4) * 4))
      def t1 = _i32(load32(tmp, (i * 4 + 1) * 4))
      def t2 = _i32(load32(tmp, (i * 4 + 2) * 4))
      def t3 = _i32(load32(tmp, (i * 4 + 3) * 4))
      def dcv = t0 + 3
      def a0 = dcv + t3
      def a1 = t1 + t2
      def a2 = t1 - t2
      def a3 = dcv - t3
      def blk = i * 4
      store32(out, _i16((a0 + a1) >> 3), (blk * 16) * 4)
      store32(out, _i16((a3 + a2) >> 3), ((blk + 1) * 16) * 4)
      store32(out, _i16((a0 - a1) >> 3), ((blk + 2) * 16) * 4)
      store32(out, _i16((a3 - a2) >> 3), ((blk + 3) * 16) * 4)
      i += 1
   }
   free(tmp)
}

;; -------------------------------------------------------------- predictors ----
;; dst offsets point into the 32-byte-stride work buffer (libwebp's BPS).
fn _avg3(int a, int b, int c) int { (a + 2 * b + c + 2) >> 2 }

fn _avg2(int a, int b) int { (a + b + 1) >> 1 }

fn _put4(ptr w, int at, int x, int y, int v) { store8(w, v, at + x + y * 32) }

fn _tm(ptr w, int at, int size) {
   def int tl = load8(w, at - 33)
   mut y = 0
   while y < size {
      def int left = load8(w, at + y * 32 - 1)
      mut x = 0
      while x < size {
         store8(w, _clamp8(load8(w, at - 32 + x) + left - tl), at + y * 32 + x)
         x += 1
      }
      y += 1
   }
}

fn _fill(ptr w, int at, int size, int v) {
   mut y = 0
   while y < size {
      mut x = 0
      while x < size {
         store8(w, v, at + y * 32 + x)
         x += 1
      }
      y += 1
   }
}

;; Whole-block prediction for 16x16 luma (size 16) and 8x8 chroma (size 8).
;; mode: 0 DC, 1 TM, 2 V, 3 H; DC drops unavailable edges as libwebp does.
fn _pred_block(ptr w, int at, int size, int mode, int mb_x, int mb_y) {
   if mode == 1 {
      _tm(w, at, size)
   } elif mode == 2 {
      mut y = 0
      while y < size {
         memcpy(w + at + y * 32, w + at - 32, size)
         y += 1
      }
   } elif mode == 3 {
      mut y = 0
      while y < size {
         def int left = load8(w, at + y * 32 - 1)
         mut x = 0
         while x < size {
            store8(w, left, at + y * 32 + x)
            x += 1
         }
         y += 1
      }
   } else {
      def shift = size == 16 ? 4 : 3
      mut sum_top = 0
      mut sum_left = 0
      mut k = 0
      while k < size {
         sum_top += load8(w, at - 32 + k)
         sum_left += load8(w, at + k * 32 - 1)
         k += 1
      }
      mut dc = 128
      if mb_x > 0 && mb_y > 0 {
         dc = (sum_top + sum_left + size) >> (shift + 1)
      } elif mb_y > 0 {
         dc = (sum_top + (size >> 1)) >> shift
      } elif mb_x > 0 {
         dc = (sum_left + (size >> 1)) >> shift
      }
      _fill(w, at, size, dc)
   }
}

;; 4x4 prediction, RFC 6386 numbering:
;; 0 DC, 1 TM, 2 VE, 3 HE, 4 LD, 5 RD, 6 VR, 7 VL, 8 HD, 9 HU.
fn _pred4(ptr w, int at, int mode) {
   def top = at - 32
   if mode == 0 {
      mut dc = 4
      mut k = 0
      while k < 4 {
         dc += load8(w, top + k) + load8(w, at + k * 32 - 1)
         k += 1
      }
      _fill(w, at, 4, dc >> 3)
      return
   }
   if mode == 1 {
      _tm(w, at, 4)
      return
   }
   if mode == 2 {
      def v0 = _avg3(load8(w, top - 1), load8(w, top), load8(w, top + 1))
      def v1 = _avg3(load8(w, top), load8(w, top + 1), load8(w, top + 2))
      def v2 = _avg3(load8(w, top + 1), load8(w, top + 2), load8(w, top + 3))
      def v3 = _avg3(load8(w, top + 2), load8(w, top + 3), load8(w, top + 4))
      mut y = 0
      while y < 4 {
         _put4(w, at, 0, y, v0)
         _put4(w, at, 1, y, v1)
         _put4(w, at, 2, y, v2)
         _put4(w, at, 3, y, v3)
         y += 1
      }
      return
   }
   def int ii = load8(w, at - 1)
   def int jj = load8(w, at + 31)
   def int kk = load8(w, at + 63)
   def int ll = load8(w, at + 95)
   def int xx = load8(w, top - 1)
   def int aa = load8(w, top)
   def int bb = load8(w, top + 1)
   def int cc = load8(w, top + 2)
   def int dd = load8(w, top + 3)
   def int ee = load8(w, top + 4)
   def int ff = load8(w, top + 5)
   def int gg = load8(w, top + 6)
   def int hh = load8(w, top + 7)
   if mode == 3 {
      def r0 = _avg3(xx, ii, jj)
      def r1 = _avg3(ii, jj, kk)
      def r2 = _avg3(jj, kk, ll)
      def r3 = _avg3(kk, ll, ll)
      mut x = 0
      while x < 4 {
         _put4(w, at, x, 0, r0)
         _put4(w, at, x, 1, r1)
         _put4(w, at, x, 2, r2)
         _put4(w, at, x, 3, r3)
         x += 1
      }
   } elif mode == 4 {
      _put4(w, at, 0, 0, _avg3(aa, bb, cc))
      def v1 = _avg3(bb, cc, dd)
      _put4(w, at, 1, 0, v1) _put4(w, at, 0, 1, v1)
      def v2 = _avg3(cc, dd, ee)
      _put4(w, at, 2, 0, v2) _put4(w, at, 1, 1, v2) _put4(w, at, 0, 2, v2)
      def v3 = _avg3(dd, ee, ff)
      _put4(w, at, 3, 0, v3) _put4(w, at, 2, 1, v3) _put4(w, at, 1, 2, v3) _put4(w, at, 0, 3, v3)
      def v4 = _avg3(ee, ff, gg)
      _put4(w, at, 3, 1, v4) _put4(w, at, 2, 2, v4) _put4(w, at, 1, 3, v4)
      def v5 = _avg3(ff, gg, hh)
      _put4(w, at, 3, 2, v5) _put4(w, at, 2, 3, v5)
      _put4(w, at, 3, 3, _avg3(gg, hh, hh))
   } elif mode == 5 {
      _put4(w, at, 0, 3, _avg3(jj, kk, ll))
      def v1 = _avg3(ii, jj, kk)
      _put4(w, at, 1, 3, v1) _put4(w, at, 0, 2, v1)
      def v2 = _avg3(xx, ii, jj)
      _put4(w, at, 2, 3, v2) _put4(w, at, 1, 2, v2) _put4(w, at, 0, 1, v2)
      def v3 = _avg3(aa, xx, ii)
      _put4(w, at, 3, 3, v3) _put4(w, at, 2, 2, v3) _put4(w, at, 1, 1, v3) _put4(w, at, 0, 0, v3)
      def v4 = _avg3(bb, aa, xx)
      _put4(w, at, 3, 2, v4) _put4(w, at, 2, 1, v4) _put4(w, at, 1, 0, v4)
      def v5 = _avg3(cc, bb, aa)
      _put4(w, at, 3, 1, v5) _put4(w, at, 2, 0, v5)
      _put4(w, at, 3, 0, _avg3(dd, cc, bb))
   } elif mode == 6 {
      def a0 = _avg2(xx, aa)
      _put4(w, at, 0, 0, a0) _put4(w, at, 1, 2, a0)
      def a1 = _avg2(aa, bb)
      _put4(w, at, 1, 0, a1) _put4(w, at, 2, 2, a1)
      def a2 = _avg2(bb, cc)
      _put4(w, at, 2, 0, a2) _put4(w, at, 3, 2, a2)
      _put4(w, at, 3, 0, _avg2(cc, dd))
      _put4(w, at, 0, 3, _avg3(kk, jj, ii))
      _put4(w, at, 0, 2, _avg3(jj, ii, xx))
      def b0 = _avg3(ii, xx, aa)
      _put4(w, at, 0, 1, b0) _put4(w, at, 1, 3, b0)
      def b1 = _avg3(xx, aa, bb)
      _put4(w, at, 1, 1, b1) _put4(w, at, 2, 3, b1)
      def b2 = _avg3(aa, bb, cc)
      _put4(w, at, 2, 1, b2) _put4(w, at, 3, 3, b2)
      _put4(w, at, 3, 1, _avg3(bb, cc, dd))
   } elif mode == 7 {
      _put4(w, at, 0, 0, _avg2(aa, bb))
      def a1 = _avg2(bb, cc)
      _put4(w, at, 1, 0, a1) _put4(w, at, 0, 2, a1)
      def a2 = _avg2(cc, dd)
      _put4(w, at, 2, 0, a2) _put4(w, at, 1, 2, a2)
      def a3 = _avg2(dd, ee)
      _put4(w, at, 3, 0, a3) _put4(w, at, 2, 2, a3)
      _put4(w, at, 0, 1, _avg3(aa, bb, cc))
      def b1 = _avg3(bb, cc, dd)
      _put4(w, at, 1, 1, b1) _put4(w, at, 0, 3, b1)
      def b2 = _avg3(cc, dd, ee)
      _put4(w, at, 2, 1, b2) _put4(w, at, 1, 3, b2)
      def b3 = _avg3(dd, ee, ff)
      _put4(w, at, 3, 1, b3) _put4(w, at, 2, 3, b3)
      _put4(w, at, 3, 2, _avg3(ee, ff, gg))
      _put4(w, at, 3, 3, _avg3(ff, gg, hh))
   } elif mode == 8 {
      def a0 = _avg2(ii, xx)
      _put4(w, at, 0, 0, a0) _put4(w, at, 2, 1, a0)
      def a1 = _avg2(jj, ii)
      _put4(w, at, 0, 1, a1) _put4(w, at, 2, 2, a1)
      def a2 = _avg2(kk, jj)
      _put4(w, at, 0, 2, a2) _put4(w, at, 2, 3, a2)
      _put4(w, at, 0, 3, _avg2(ll, kk))
      _put4(w, at, 3, 0, _avg3(aa, bb, cc))
      _put4(w, at, 2, 0, _avg3(xx, aa, bb))
      def b0 = _avg3(ii, xx, aa)
      _put4(w, at, 1, 0, b0) _put4(w, at, 3, 1, b0)
      def b1 = _avg3(jj, ii, xx)
      _put4(w, at, 1, 1, b1) _put4(w, at, 3, 2, b1)
      def b2 = _avg3(kk, jj, ii)
      _put4(w, at, 1, 2, b2) _put4(w, at, 3, 3, b2)
      _put4(w, at, 1, 3, _avg3(ll, kk, jj))
   } else {
      _put4(w, at, 0, 0, _avg2(ii, jj))
      def a1 = _avg2(jj, kk)
      _put4(w, at, 2, 0, a1) _put4(w, at, 0, 1, a1)
      def a2 = _avg2(kk, ll)
      _put4(w, at, 2, 1, a2) _put4(w, at, 0, 2, a2)
      _put4(w, at, 1, 0, _avg3(ii, jj, kk))
      def b1 = _avg3(jj, kk, ll)
      _put4(w, at, 3, 0, b1) _put4(w, at, 1, 1, b1)
      def b2 = _avg3(kk, ll, ll)
      _put4(w, at, 3, 1, b2) _put4(w, at, 1, 2, b2)
      _put4(w, at, 3, 2, ll) _put4(w, at, 2, 2, ll)
      _put4(w, at, 0, 3, ll) _put4(w, at, 1, 3, ll) _put4(w, at, 2, 3, ll) _put4(w, at, 3, 3, ll)
   }
}

;; ------------------------------------------------------------- loop filter ----
fn _sclip1(int v) int { v < -128 ? -128 : v > 127 ? 127 : v }

fn _sclip2(int v) int { v < -16 ? -16 : v > 15 ? 15 : v }

fn _abs0(int v) int { v < 0 ? -v : v }

fn _do_filter2(ptr p, int at, int step) {
   def int p1 = load8(p, at - 2 * step)
   def int p0 = load8(p, at - step)
   def int q0 = load8(p, at)
   def int q1 = load8(p, at + step)
   def a = 3 * (q0 - p0) + _sclip1(p1 - q1)
   def a1 = _sclip2((a + 4) >> 3)
   def a2 = _sclip2((a + 3) >> 3)
   store8(p, _clamp8(p0 + a2), at - step)
   store8(p, _clamp8(q0 - a1), at)
}

fn _do_filter4(ptr p, int at, int step) {
   def int p1 = load8(p, at - 2 * step)
   def int p0 = load8(p, at - step)
   def int q0 = load8(p, at)
   def int q1 = load8(p, at + step)
   def a = 3 * (q0 - p0)
   def a1 = _sclip2((a + 4) >> 3)
   def a2 = _sclip2((a + 3) >> 3)
   def a3 = (a1 + 1) >> 1
   store8(p, _clamp8(p1 + a3), at - 2 * step)
   store8(p, _clamp8(p0 + a2), at - step)
   store8(p, _clamp8(q0 - a1), at)
   store8(p, _clamp8(q1 - a3), at + step)
}

fn _do_filter6(ptr p, int at, int step) {
   def int p2 = load8(p, at - 3 * step)
   def int p1 = load8(p, at - 2 * step)
   def int p0 = load8(p, at - step)
   def int q0 = load8(p, at)
   def int q1 = load8(p, at + step)
   def int q2 = load8(p, at + 2 * step)
   def a = _sclip1(3 * (q0 - p0) + _sclip1(p1 - q1))
   def a1 = (27 * a + 63) >> 7
   def a2 = (18 * a + 63) >> 7
   def a3 = (9 * a + 63) >> 7
   store8(p, _clamp8(p2 + a3), at - 3 * step)
   store8(p, _clamp8(p1 + a2), at - 2 * step)
   store8(p, _clamp8(p0 + a1), at - step)
   store8(p, _clamp8(q0 - a1), at)
   store8(p, _clamp8(q1 - a2), at + step)
   store8(p, _clamp8(q2 - a3), at + 2 * step)
}

fn _hev(ptr p, int at, int step, int thresh) bool {
   def int p1 = load8(p, at - 2 * step)
   def int p0 = load8(p, at - step)
   def int q0 = load8(p, at)
   def int q1 = load8(p, at + step)
   _abs0(p1 - p0) > thresh || _abs0(q1 - q0) > thresh
}

fn _needs_filter(ptr p, int at, int step, int t) bool {
   def int p1 = load8(p, at - 2 * step)
   def int p0 = load8(p, at - step)
   def int q0 = load8(p, at)
   def int q1 = load8(p, at + step)
   4 * _abs0(p0 - q0) + _abs0(p1 - q1) <= t
}

fn _needs_filter2(ptr p, int at, int step, int t, int it) bool {
   def int p3 = load8(p, at - 4 * step)
   def int p2 = load8(p, at - 3 * step)
   def int p1 = load8(p, at - 2 * step)
   def int p0 = load8(p, at - step)
   def int q0 = load8(p, at)
   def int q1 = load8(p, at + step)
   def int q2 = load8(p, at + 2 * step)
   def int q3 = load8(p, at + 3 * step)
   if 4 * _abs0(p0 - q0) + _abs0(p1 - q1) > t { return false }
   _abs0(p3 - p2) <= it && _abs0(p2 - p1) <= it && _abs0(p1 - p0) <= it &&
   _abs0(q3 - q2) <= it && _abs0(q2 - q1) <= it && _abs0(q1 - q0) <= it
}

;; Simple filter across `count` positions starting at `at`: hstep crosses the
;; edge, vstep walks along it.
fn _simple_edge(ptr p, int at, int hstep, int vstep, int thresh) {
   def t2 = 2 * thresh + 1
   mut i = 0
   while i < 16 {
      def pos = at + i * vstep
      if _needs_filter(p, pos, hstep, t2) { _do_filter2(p, pos, hstep) }
      i += 1
   }
}

fn _complex_edge(ptr p, int at, int hstep, int vstep, int size, int thresh, int ithresh, int hev_t, bool mb_edge) {
   def t2 = 2 * thresh + 1
   mut i = 0
   while i < size {
      def pos = at + i * vstep
      if _needs_filter2(p, pos, hstep, t2, ithresh) {
         if _hev(p, pos, hstep, hev_t) { _do_filter2(p, pos, hstep) }
         elif mb_edge { _do_filter6(p, pos, hstep) }
         else { _do_filter4(p, pos, hstep) }
      }
      i += 1
   }
}

;; ---------------------------------------------------------------- output ----
fn _yuv_r(int y, int v) int { _yuv_clip(((y * 19077) >> 8) + ((v * 26149) >> 8) - 14234) }

fn _yuv_g(int y, int u, int v) int { _yuv_clip(((y * 19077) >> 8) - ((u * 6419) >> 8) - ((v * 13320) >> 8) + 8708) }

fn _yuv_b(int y, int u) int { _yuv_clip(((y * 19077) >> 8) + ((u * 33050) >> 8) - 17685) }

fn _yuv_clip(int v) int { (v & ~16383) == 0 ? v >> 6 : v < 0 ? 0 : 255 }

fn _rgb_px(ptr out, int at, int y, int u, int v) {
   store8(out, _yuv_r(y, v), at)
   store8(out, _yuv_g(y, u, v), at + 1)
   store8(out, _yuv_b(y, u), at + 2)
   store8(out, 255, at + 3)
}

;; libwebp's fancy upsampler for one pair of output rows (bottom optional).
fn _upsample_pair(ptr yp, int ystride, int top_y, int bot_y, ptr up, ptr vp, int uvstride,
   int top_uv, int cur_uv, ptr out, int top_out, int bot_out, int len) {
   def tu_row = top_uv * uvstride
   def cu_row = cur_uv * uvstride
   mut int tl_u = load8(up, tu_row)
   mut int tl_v = load8(vp, tu_row)
   mut int l_u = load8(up, cu_row)
   mut int l_v = load8(vp, cu_row)
   _rgb_px(out, top_out, load8(yp, top_y * ystride), (3 * tl_u + l_u + 2) >> 2, (3 * tl_v + l_v + 2) >> 2)
   if bot_y >= 0 {
      _rgb_px(out, bot_out, load8(yp, bot_y * ystride), (3 * l_u + tl_u + 2) >> 2, (3 * l_v + tl_v + 2) >> 2)
   }
   def last_pair = (len - 1) >> 1
   mut x = 1
   while x <= last_pair {
      def int t_u = load8(up, tu_row + x)
      def int t_v = load8(vp, tu_row + x)
      def int c_u = load8(up, cu_row + x)
      def int c_v = load8(vp, cu_row + x)
      def avg_u = tl_u + t_u + l_u + c_u + 8
      def avg_v = tl_v + t_v + l_v + c_v + 8
      def d12_u = (avg_u + 2 * (t_u + l_u)) >> 3
      def d12_v = (avg_v + 2 * (t_v + l_v)) >> 3
      def d03_u = (avg_u + 2 * (tl_u + c_u)) >> 3
      def d03_v = (avg_v + 2 * (tl_v + c_v)) >> 3
      def x1 = 2 * x - 1
      def x2 = 2 * x
      _rgb_px(out, top_out + x1 * 4, load8(yp, top_y * ystride + x1), (d12_u + tl_u) >> 1, (d12_v + tl_v) >> 1)
      _rgb_px(out, top_out + x2 * 4, load8(yp, top_y * ystride + x2), (d03_u + t_u) >> 1, (d03_v + t_v) >> 1)
      if bot_y >= 0 {
         _rgb_px(out, bot_out + x1 * 4, load8(yp, bot_y * ystride + x1), (d03_u + l_u) >> 1, (d03_v + l_v) >> 1)
         _rgb_px(out, bot_out + x2 * 4, load8(yp, bot_y * ystride + x2), (d12_u + c_u) >> 1, (d12_v + c_v) >> 1)
      }
      tl_u = t_u
      tl_v = t_v
      l_u = c_u
      l_v = c_v
      x += 1
   }
   if (len & 1) == 0 {
      def xl = len - 1
      _rgb_px(out, top_out + xl * 4, load8(yp, top_y * ystride + xl), (3 * tl_u + l_u + 2) >> 2, (3 * tl_v + l_v + 2) >> 2)
      if bot_y >= 0 {
         _rgb_px(out, bot_out + xl * 4, load8(yp, bot_y * ystride + xl), (3 * l_u + tl_u + 2) >> 2, (3 * l_v + tl_v + 2) >> 2)
      }
   }
}

;; ---------------------------------------------------------------- decoder ----
def _W_Y = 40 ;; BPS + 8
def _W_U = 584 ;; Y + 16 * BPS + BPS
def _W_V = 600 ;; U + 16

fn _decode_frame(str d, int offset, int size, int w, int h, int first_size) any {
   if !_vt_init() { return 0 }
   def end = offset + size
   def first_start = offset + 10
   def first_end = first_start + first_size
   if first_end > end { return 0 }
   def ptr br = zalloc(56 * 9)
   if !br { return 0 }
   defer { free(br) }
   _br_init(br, d, first_start, first_end)
   _br_bit(br, 128) ;; color space
   _br_bit(br, 128) ;; clamping type
   ;; Segment header.
   def use_segment = _br_bit(br, 128)
   mut update_map = 0
   mut absolute = 0
   def ptr seg = zalloc(64)
   if !seg { return 0 }
   defer { free(seg) }
   ;; seg: quantizer[4] at 0, filter[4] at 16, tree probs[3] at 32 (i32 each)
   store32(seg, 255, 32)
   store32(seg, 255, 36)
   store32(seg, 255, 40)
   if use_segment {
      update_map = _br_bit(br, 128)
      if _br_bit(br, 128) {
         absolute = _br_bit(br, 128)
         mut s = 0
         while s < 4 {
            store32(seg, _br_bit(br, 128) ? _br_signed_value(br, 7) : 0, s * 4)
            s += 1
         }
         s = 0
         while s < 4 {
            store32(seg, _br_bit(br, 128) ? _br_signed_value(br, 6) : 0, 16 + s * 4)
            s += 1
         }
      }
      if update_map {
         mut s = 0
         while s < 3 {
            store32(seg, _br_bit(br, 128) ? _br_value(br, 8) : 255, 32 + s * 4)
            s += 1
         }
      }
   }
   ;; Filter header.
   def simple = _br_bit(br, 128)
   def level = _br_value(br, 6)
   def sharpness = _br_value(br, 3)
   def use_lf_delta = _br_bit(br, 128)
   mut ref_delta0 = 0
   mut mode_delta0 = 0
   if use_lf_delta && _br_bit(br, 128) {
      mut k = 0
      while k < 4 {
         if _br_bit(br, 128) {
            def v = _br_signed_value(br, 6)
            if k == 0 { ref_delta0 = v }
         }
         k += 1
      }
      k = 0
      while k < 4 {
         if _br_bit(br, 128) {
            def v = _br_signed_value(br, 6)
            if k == 0 { mode_delta0 = v }
         }
         k += 1
      }
   }
   def filter_type = level == 0 ? 0 : simple ? 1 : 2
   if load64(br, 40) { return 0 }
   ;; Partitions.
   def last_part = (1 << _br_value(br, 2)) - 1
   if end - first_end < 3 * last_part { return 0 }
   mut part_start = first_end + 3 * last_part
   mut size_left = end - first_end - 3 * last_part
   mut pi = 0
   while pi < last_part {
      def sz = first_end + 3 * pi
      mut int psize = load8(d, sz) | (load8(d, sz + 1) << 8) | (load8(d, sz + 2) << 16)
      if psize > size_left { psize = size_left }
      _br_init(br + 56 * (pi + 1), d, part_start, part_start + psize)
      part_start += psize
      size_left -= psize
      pi += 1
   }
   _br_init(br + 56 * (last_part + 1), d, part_start, part_start + size_left)
   if part_start >= end { return 0 }
   ;; Quantizers: per segment y1 dc/ac, y2 dc/ac, uv dc/ac (i32 each).
   def base_q = _br_value(br, 7)
   def dq_y1_dc = _br_bit(br, 128) ? _br_signed_value(br, 4) : 0
   def dq_y2_dc = _br_bit(br, 128) ? _br_signed_value(br, 4) : 0
   def dq_y2_ac = _br_bit(br, 128) ? _br_signed_value(br, 4) : 0
   def dq_uv_dc = _br_bit(br, 128) ? _br_signed_value(br, 4) : 0
   def dq_uv_ac = _br_bit(br, 128) ? _br_signed_value(br, 4) : 0
   def ptr quant = zalloc(4 * 6 * 4)
   if !quant { return 0 }
   defer { free(quant) }
   mut s = 0
   while s < 4 {
      mut q = base_q
      if use_segment {
         q = _i32(load32(seg, s * 4))
         if !absolute { q += base_q }
      }
      def at = s * 24
      store32(quant, load16(_vt, _VT_DC + _qclip(q + dq_y1_dc, 127) * 2), at)
      store32(quant, load16(_vt, _VT_AC + _qclip(q, 127) * 2), at + 4)
      store32(quant, load16(_vt, _VT_DC + _qclip(q + dq_y2_dc, 127) * 2) * 2, at + 8)
      mut y2ac = (load16(_vt, _VT_AC + _qclip(q + dq_y2_ac, 127) * 2) * 101581) >> 16
      if y2ac < 8 { y2ac = 8 }
      store32(quant, y2ac, at + 12)
      store32(quant, load16(_vt, _VT_DC + _qclip(q + dq_uv_dc, 117) * 2), at + 16)
      store32(quant, load16(_vt, _VT_AC + _qclip(q + dq_uv_ac, 127) * 2), at + 20)
      s += 1
   }
   _br_bit(br, 128) ;; update_proba, unused for a single keyframe
   def ptr probs = malloc(1056)
   if !probs { return 0 }
   defer { free(probs) }
   mut i = 0
   while i < 1056 {
      store8(probs, _br_bit(br, load8(_vt, _VT_UPDATE + i)) ? _br_value(br, 8) : load8(_vt, _VT_COEFF + i), i)
      i += 1
   }
   def use_skip = _br_bit(br, 128)
   mut skip_p = 0
   if use_skip { skip_p = _br_value(br, 8) }
   if load64(br, 40) { return 0 }
   ;; Filter strengths per [segment][i4x4]: limit, ilevel, hev threshold.
   def ptr fstr = zalloc(8 * 3 * 4)
   if !fstr { return 0 }
   defer { free(fstr) }
   if filter_type > 0 {
      s = 0
      while s < 4 {
         mut base_level = level
         if use_segment {
            base_level = _i32(load32(seg, 16 + s * 4))
            if !absolute { base_level += level }
         }
         mut i4 = 0
         while i4 < 2 {
            mut lv = base_level
            if use_lf_delta {
               lv += ref_delta0
               if i4 { lv += mode_delta0 }
            }
            lv = lv < 0 ? 0 : lv > 63 ? 63 : lv
            def at = (s * 2 + i4) * 12
            if lv > 0 {
               mut ilevel = lv
               if sharpness > 0 {
                  ilevel = sharpness > 4 ? ilevel >> 2 : ilevel >> 1
                  if ilevel > 9 - sharpness { ilevel = 9 - sharpness }
               }
               if ilevel < 1 { ilevel = 1 }
               store32(fstr, 2 * lv + ilevel, at)
               store32(fstr, ilevel, at + 4)
               store32(fstr, lv >= 40 ? 2 : lv >= 15 ? 1 : 0, at + 8)
            }
            i4 += 1
         }
         s += 1
      }
   }
   def mbw = (w + 15) >> 4
   def mbh = (h + 15) >> 4
   def ystride = mbw * 16
   def uvstride = mbw * 8
   def ptr yp = zalloc(ystride * mbh * 16 + 32)
   def ptr up = zalloc(uvstride * mbh * 8 + 32)
   def ptr vp = zalloc(uvstride * mbh * 8 + 32)
   def ptr wb = zalloc(32 * 26 + 32)
   def ptr top_y = zalloc(mbw * 32 + 32) ;; 16 y + 8 u + 8 v per MB column
   def ptr intra_t = zalloc(mbw * 4 + 8)
   def ptr top_nz = zalloc(mbw * 2 + 8) ;; nz bits, nz_dc per MB column
   def ptr coeffs = zalloc(384 * 4)
   def ptr dcb = zalloc(64)
   def ptr minfo = zalloc(mbw * mbh * 4 + 8) ;; filter limit index, inner flag
   defer {
      free(wb) free(top_y) free(intra_t) free(top_nz) free(coeffs) free(dcb) free(minfo)
   }
   if !yp || !up || !vp || !wb || !top_y || !intra_t || !top_nz || !coeffs || !dcb || !minfo {
      if yp { free(yp) }
      if up { free(up) }
      if vp { free(vp) }
      return 0
   }
   mut ok = true
   def ptr modes = zalloc(32)
   defer { free(modes) }
   mut mb_y = 0
   while mb_y < mbh && ok {
      def ptr tbr = br + 56 * ((mb_y & last_part) + 1)
      mut intra_l0 = 0
      mut intra_l1 = 0
      mut intra_l2 = 0
      mut intra_l3 = 0
      mut left_nz = 0
      mut left_nz_dc = 0
      ;; Row borders (libwebp ReconstructRow).
      mut j = 0
      while j < 16 {
         store8(wb, 129, _W_Y + j * 32 - 1)
         j += 1
      }
      j = 0
      while j < 8 {
         store8(wb, 129, _W_U + j * 32 - 1)
         store8(wb, 129, _W_V + j * 32 - 1)
         j += 1
      }
      if mb_y > 0 {
         store8(wb, 129, _W_Y - 33)
         store8(wb, 129, _W_U - 33)
         store8(wb, 129, _W_V - 33)
      } else {
         memset(wb + _W_Y - 33, 127, 21)
         memset(wb + _W_U - 33, 127, 9)
         memset(wb + _W_V - 33, 127, 9)
      }
      mut mb_x = 0
      while mb_x < mbw && ok {
         ;; Intra modes from the first partition.
         mut segment = 0
         if update_map {
            segment = _br_bit(br, load32(seg, 32)) == 0
            ? _br_bit(br, load32(seg, 36))
            : _br_bit(br, load32(seg, 40)) + 2
         }
         mut skip = use_skip ? _br_bit(br, skip_p) : 0
         def is_i4x4 = _br_bit(br, 145) == 0
         mut ymode = 0
         if !is_i4x4 {
            ymode = _br_bit(br, 156) ? (_br_bit(br, 128) ? 1 : 3) : (_br_bit(br, 163) ? 2 : 0)
            store32(intra_t, ymode * 0x01010101, mb_x * 4)
            intra_l0 = ymode
            intra_l1 = ymode
            intra_l2 = ymode
            intra_l3 = ymode
         } else {
            mut yy = 0
            while yy < 4 {
               mut left = yy == 0 ? intra_l0 : yy == 1 ? intra_l1 : yy == 2 ? intra_l2 : intra_l3
               mut xx = 0
               while xx < 4 {
                  def int above = load8(intra_t, mb_x * 4 + xx)
                  def pbase = _VT_BMODE + (above * 10 + left) * 9
                  mut node = 0
                  mut leaf = -1
                  while leaf < 0 {
                     def int next = load8(_vt, _VT_BTREE + node + _br_bit(br, load8(_vt, pbase + (node >> 1))))
                     if next >= 128 { leaf = next - 128 } else { node = next }
                  }
                  store8(intra_t, leaf, mb_x * 4 + xx)
                  store8(modes, leaf, yy * 4 + xx)
                  left = leaf
                  xx += 1
               }
               if yy == 0 { intra_l0 = left }
               elif yy == 1 { intra_l1 = left }
               elif yy == 2 { intra_l2 = left }
               else { intra_l3 = left }
               yy += 1
            }
         }
         def uvmode = _br_bit(br, 142) == 0 ? 0 : _br_bit(br, 114) == 0 ? 2 : _br_bit(br, 183) ? 1 : 3
         ;; Residuals from the token partition (libwebp ParseResiduals).
         memset(coeffs, 0, 384 * 4)
         def qa = segment * 24
         mut int nz_top = load8(top_nz, mb_x * 2)
         mut int nz_top_dc = load8(top_nz, mb_x * 2 + 1)
         if !skip {
            mut non_zero = 0
            mut first = 0
            mut ac_type = 3
            if !is_i4x4 {
               memset(dcb, 0, 64)
               def nz = _coeffs(tbr, probs, 1, nz_top_dc + left_nz_dc, load32(quant, qa + 8), load32(quant, qa + 12), 0, dcb)
               nz_top_dc = nz > 0 ? 1 : 0
               left_nz_dc = nz_top_dc
               if nz > 1 {
                  _iwht_into(dcb, coeffs)
               } else {
                  def dc0 = _i16((_cf(dcb, 0) + 3) >> 3)
                  mut k = 0
                  while k < 16 {
                     store32(coeffs, dc0, k * 64)
                     k += 1
                  }
               }
               first = 1
               ac_type = 0
            }
            mut tnz = nz_top & 0x0f
            mut lnz = left_nz & 0x0f
            mut blk = 0
            mut yy = 0
            while yy < 4 {
               mut l = lnz & 1
               mut code = 0
               mut xx = 0
               while xx < 4 {
                  def ctx = l + (tnz & 1)
                  def cbase = blk * 16
                  def nz = _coeffs(tbr, probs, ac_type, ctx, load32(quant, qa), load32(quant, qa + 4), first, coeffs + cbase * 4)
                  l = nz > first ? 1 : 0
                  tnz = (tnz >> 1) | (l << 7)
                  code = _nz_code(code, nz, _cf(coeffs, cbase) != 0)
                  blk += 1
                  xx += 1
               }
               tnz = tnz >> 4
               lnz = (lnz >> 1) | (l << 7)
               non_zero = non_zero | code
               yy += 1
            }
            mut out_t = tnz
            mut out_l = lnz >> 4
            mut ch = 0
            while ch < 4 {
               mut code = 0
               mut ctnz = nz_top >> (4 + ch)
               mut clnz = left_nz >> (4 + ch)
               mut cy = 0
               while cy < 2 {
                  mut l = clnz & 1
                  mut cx = 0
                  while cx < 2 {
                     def ctx = l + (ctnz & 1)
                     def cbase = blk * 16
                     def nz = _coeffs(tbr, probs, 2, ctx, load32(quant, qa + 16), load32(quant, qa + 20), 0, coeffs + cbase * 4)
                     l = nz > 0 ? 1 : 0
                     ctnz = (ctnz >> 1) | (l << 3)
                     code = _nz_code(code, nz, _cf(coeffs, cbase) != 0)
                     blk += 1
                     cx += 1
                  }
                  ctnz = ctnz >> 2
                  clnz = (clnz >> 1) | (l << 5)
                  cy += 1
               }
               non_zero = non_zero | code
               out_t = out_t | ((ctnz << 4) << ch)
               out_l = out_l | ((clnz & 0xf0) << ch)
               ch += 2
            }
            nz_top = out_t & 0xff
            left_nz = out_l & 0xff
            skip = non_zero == 0 ? 1 : 0
         } else {
            nz_top = 0
            left_nz = 0
            if !is_i4x4 {
               nz_top_dc = 0
               left_nz_dc = 0
            }
         }
         store8(top_nz, nz_top, mb_x * 2)
         store8(top_nz, nz_top_dc, mb_x * 2 + 1)
         if load64(tbr, 40) { ok = false }
         if filter_type > 0 {
            store8(minfo, segment * 2 + (is_i4x4 ? 1 : 0), (mb_y * mbw + mb_x) * 4)
            store8(minfo, (is_i4x4 || !skip) ? 1 : 0, (mb_y * mbw + mb_x) * 4 + 1)
         }
         ;; Reconstruction (libwebp ReconstructRow).
         if mb_x > 0 {
            j = -1
            while j < 16 {
               memcpy(wb + _W_Y + j * 32 - 4, wb + _W_Y + j * 32 + 12, 4)
               j += 1
            }
            j = -1
            while j < 8 {
               memcpy(wb + _W_U + j * 32 - 4, wb + _W_U + j * 32 + 4, 4)
               memcpy(wb + _W_V + j * 32 - 4, wb + _W_V + j * 32 + 4, 4)
               j += 1
            }
         }
         def tcol = mb_x * 32
         if mb_y > 0 {
            memcpy(wb + _W_Y - 32, top_y + tcol, 16)
            memcpy(wb + _W_U - 32, top_y + tcol + 16, 8)
            memcpy(wb + _W_V - 32, top_y + tcol + 24, 8)
         }
         if is_i4x4 {
            def tr = _W_Y - 32 + 16
            if mb_y > 0 {
               if mb_x >= mbw - 1 {
                  memset(wb + tr, load8(top_y, tcol + 15), 4)
               } else {
                  memcpy(wb + tr, top_y + tcol + 32, 4)
               }
            }
            memcpy(wb + tr + 128, wb + tr, 4)
            memcpy(wb + tr + 256, wb + tr, 4)
            memcpy(wb + tr + 384, wb + tr, 4)
            mut n = 0
            while n < 16 {
               def at = _W_Y + (n & 3) * 4 + (n >> 2) * 128
               _pred4(wb, at, load8(modes, n))
               _idct_add(coeffs, n * 16, wb, at)
               n += 1
            }
         } else {
            _pred_block(wb, _W_Y, 16, ymode, mb_x, mb_y)
            mut n = 0
            while n < 16 {
               _idct_add(coeffs, n * 16, wb, _W_Y + (n & 3) * 4 + (n >> 2) * 128)
               n += 1
            }
         }
         _pred_block(wb, _W_U, 8, uvmode, mb_x, mb_y)
         _pred_block(wb, _W_V, 8, uvmode, mb_x, mb_y)
         mut n = 0
         while n < 4 {
            def off = (n & 1) * 4 + (n >> 1) * 128
            _idct_add(coeffs, (16 + n) * 16, wb, _W_U + off)
            _idct_add(coeffs, (20 + n) * 16, wb, _W_V + off)
            n += 1
         }
         if mb_y < mbh - 1 {
            memcpy(top_y + tcol, wb + _W_Y + 15 * 32, 16)
            memcpy(top_y + tcol + 16, wb + _W_U + 7 * 32, 8)
            memcpy(top_y + tcol + 24, wb + _W_V + 7 * 32, 8)
         }
         j = 0
         while j < 16 {
            memcpy(yp + (mb_y * 16 + j) * ystride + mb_x * 16, wb + _W_Y + j * 32, 16)
            j += 1
         }
         j = 0
         while j < 8 {
            memcpy(up + (mb_y * 8 + j) * uvstride + mb_x * 8, wb + _W_U + j * 32, 8)
            memcpy(vp + (mb_y * 8 + j) * uvstride + mb_x * 8, wb + _W_V + j * 32, 8)
            j += 1
         }
         mb_x += 1
      }
      if load64(br, 40) { ok = false }
      mb_y += 1
   }
   if !ok {
      free(yp) free(up) free(vp)
      return 0
   }
   ;; Loop filter in macroblock raster order (libwebp DoFilter).
   if filter_type > 0 {
      mb_y = 0
      while mb_y < mbh {
         mut mb_x = 0
         while mb_x < mbw {
            def mi = (mb_y * mbw + mb_x) * 4
            def int fa = load8(minfo, mi) * 12
            def limit = _i32(load32(fstr, fa))
            if limit > 0 {
               def int ilevel = load32(fstr, fa + 4)
               def int hev_t = load32(fstr, fa + 8)
               def bool inner = load8(minfo, mi + 1) != 0
               def ya = mb_y * 16 * ystride + mb_x * 16
               if filter_type == 1 {
                  if mb_x > 0 { _simple_edge(yp, ya, 1, ystride, limit + 4) }
                  if inner {
                     _simple_edge(yp, ya + 4, 1, ystride, limit)
                     _simple_edge(yp, ya + 8, 1, ystride, limit)
                     _simple_edge(yp, ya + 12, 1, ystride, limit)
                  }
                  if mb_y > 0 { _simple_edge(yp, ya, ystride, 1, limit + 4) }
                  if inner {
                     _simple_edge(yp, ya + 4 * ystride, ystride, 1, limit)
                     _simple_edge(yp, ya + 8 * ystride, ystride, 1, limit)
                     _simple_edge(yp, ya + 12 * ystride, ystride, 1, limit)
                  }
               } else {
                  def ca = mb_y * 8 * uvstride + mb_x * 8
                  if mb_x > 0 {
                     _complex_edge(yp, ya, 1, ystride, 16, limit + 4, ilevel, hev_t, true)
                     _complex_edge(up, ca, 1, uvstride, 8, limit + 4, ilevel, hev_t, true)
                     _complex_edge(vp, ca, 1, uvstride, 8, limit + 4, ilevel, hev_t, true)
                  }
                  if inner {
                     _complex_edge(yp, ya + 4, 1, ystride, 16, limit, ilevel, hev_t, false)
                     _complex_edge(yp, ya + 8, 1, ystride, 16, limit, ilevel, hev_t, false)
                     _complex_edge(yp, ya + 12, 1, ystride, 16, limit, ilevel, hev_t, false)
                     _complex_edge(up, ca + 4, 1, uvstride, 8, limit, ilevel, hev_t, false)
                     _complex_edge(vp, ca + 4, 1, uvstride, 8, limit, ilevel, hev_t, false)
                  }
                  if mb_y > 0 {
                     _complex_edge(yp, ya, ystride, 1, 16, limit + 4, ilevel, hev_t, true)
                     _complex_edge(up, ca, uvstride, 1, 8, limit + 4, ilevel, hev_t, true)
                     _complex_edge(vp, ca, uvstride, 1, 8, limit + 4, ilevel, hev_t, true)
                  }
                  if inner {
                     _complex_edge(yp, ya + 4 * ystride, ystride, 1, 16, limit, ilevel, hev_t, false)
                     _complex_edge(yp, ya + 8 * ystride, ystride, 1, 16, limit, ilevel, hev_t, false)
                     _complex_edge(yp, ya + 12 * ystride, ystride, 1, 16, limit, ilevel, hev_t, false)
                     _complex_edge(up, ca + 4 * uvstride, uvstride, 1, 8, limit, ilevel, hev_t, false)
                     _complex_edge(vp, ca + 4 * uvstride, uvstride, 1, 8, limit, ilevel, hev_t, false)
                  }
               }
            }
            mb_x += 1
         }
         mb_y += 1
      }
   }
   ;; Fancy upsampling and YUV -> RGBA (libwebp EmitFancyRGB).
   def ptr raw = malloc(w * h * 4 + 32)
   if !raw {
      free(yp) free(up) free(vp)
      return 0
   }
   def row_bytes = w * 4
   _upsample_pair(yp, ystride, 0, -1, up, vp, uvstride, 0, 0, raw, 0, 0, w)
   mut y = 0
   mut uv = 0
   while y + 2 < h {
      _upsample_pair(yp, ystride, y + 1, y + 2, up, vp, uvstride, uv, uv + 1, raw, (y + 1) * row_bytes, (y + 2) * row_bytes, w)
      uv += 1
      y += 2
   }
   if (h & 1) == 0 && h > 1 {
      _upsample_pair(yp, ystride, h - 1, -1, up, vp, uvstride, uv, uv, raw, (h - 1) * row_bytes, 0, w)
   }
   free(yp) free(up) free(vp)
   {"width":w,"height":h,"channels":4,"data":init_str(raw,w*h*4)}
}

fn _qclip(int v, int m) int { v < 0 ? 0 : v > m ? m : v }

;; Decodes a VP8 keyframe chunk (RFC 6386 frame header) to RGBA.
fn decode(str data, int offset, int size) any {
   if offset < 0 || size < 10 || offset > data.len || size > data.len - offset { return 0 }
   def int tag = load8(data, offset) | (load8(data, offset + 1) << 8) | (load8(data, offset + 2) << 16)
   def key_frame = (tag & 1) == 0
   def profile = (tag >> 1) & 7
   def show = (tag >> 4) & 1
   def first_size = tag >> 5
   if !key_frame || profile > 3 || !show { return 0 }
   if load8(data, offset + 3) != 0x9d || load8(data, offset + 4) != 0x01 || load8(data, offset + 5) != 0x2a { return 0 }
   def w = (load8(data, offset + 6) | (load8(data, offset + 7) << 8)) & 0x3fff
   def h = (load8(data, offset + 8) | (load8(data, offset + 9) << 8)) & 0x3fff
   if w < 1 || h < 1 || w * h > 16777216 || first_size > size - 10 { return 0 }
   _decode_frame(data, offset, size, w, h, first_size)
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
   def int flags = load8(data, offset)
   def compression = flags & 3
   def filter = (flags >> 2) & 3
   ;; Bits 4-5 name the encoder's pre-processing (level reduction), which
   ;; needs no decoder work; bits 6-7 are reserved.
   if compression > 1 || (flags & 0xC0) != 0 { return 0 }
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

fn encode(any img, list coeff_update_probs, int quality=75) any {
   "Encodes RGBA8 images as a lossy VP8 keyframe(quality 0..100)."
   _ve_encode(img, _ve_coeff_update_probs(), quality)
}

;; ------------------------------------------------------------------ VP8L ----
;; WebP lossless bitstream decoder and encoder.
fn _bits(ptr s, int n) int {
   def int p = load64(s, 8)
   def int limit = load64(s, 16)
   if load64(s, 24) != 0 || p + n > limit {
      store64(s, 1, 24)
      return 0
   }
   store64(s, p + n, 8)
   if n == 0 { return 0 }
   def ptr base = load64(s, 0)
   def at = p >> 3
   mut v = 0
   if p + 64 <= limit {
      v = load64(base, at)
   } else {
      def end = (limit + 7) >> 3
      mut k = 0
      while k < 8 && at + k < end {
         v = v | (load8(base, at + k) << (8 * k))
         k += 1
      }
   }
   (v >> (p & 7)) & ((1 << n) - 1)
}

;; Peeks up to `n` bits without consuming them; bits past the end read as 0.
fn _peek(ptr s, int n) int {
   def int p = load64(s, 8)
   def int limit = load64(s, 16)
   def ptr base = load64(s, 0)
   def at = p >> 3
   mut v = 0
   if p + 64 <= limit {
      v = load64(base, at)
   } else {
      def end = (limit + 7) >> 3
      mut k = 0
      while k < 8 && at + k < end {
         v = v | (load8(base, at + k) << (8 * k))
         k += 1
      }
   }
   (v >> (p & 7)) & ((1 << n) - 1)
}

fn _failed(ptr s) bool { load64(s, 24) != 0 }

fn _fail(ptr s) { store64(s, 1, 24) }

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
      def int len = load8(lengths, i)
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
   ;; Lookup block: [canonical tree, single, max_len, width], then 2^width
   ;; u32 entries (symbol << 4 | length) indexed by the next stream bits.
   def width = max_len < 8 ? max_len : 8
   def ptr lut = zalloc(32 + (4 << width))
   if !lut || !_l_keep_tree(lut) {
      if lut { free(lut) }
      return 0
   }
   store64(lut, t, 0)
   store64(lut, load64(t, 0), 8)
   store64(lut, max_len, 16)
   store64(lut, width, 24)
   mut k = 1
   while k <= width {
      def int count = load64(t, _L_COUNTS + k * 8)
      def int first = load64(t, _L_FIRST + k * 8)
      def int start = load64(t, _L_OFFSETS + k * 8)
      mut j = 0
      while j < count {
         def code = first + j
         mut rev = 0
         mut b = 0
         while b < k {
            rev = (rev << 1) | ((code >> b) & 1)
            b += 1
         }
         def entry = (load32(t, _L_SYMBOLS + (start + j) * 4) << 4) | k
         mut at = rev
         while at < (1 << width) {
            store32(lut, entry, 32 + at * 4)
            at += 1 << k
         }
         j += 1
      }
      k += 1
   }
   lut
}

fn _symbol(ptr s, ptr lut) int {
   if !lut {
      _fail(s)
      return 0
   }
   def int single = load64(lut, 8)
   if single >= 0 { return single }
   def int width = load64(lut, 24)
   def int entry = load32(lut, 32 + _peek(s, width) * 4)
   if entry != 0 {
      _bits(s, entry & 15)
      return entry >> 4
   }
   ;; Codes longer than the table: canonical walk, one bit at a time.
   def ptr t = load64(lut, 0)
   def int max_len = load64(lut, 16)
   mut code = 0
   mut k = 1
   while k <= max_len {
      code = (code << 1) | _bits(s, 1)
      if _failed(s) { return 0 }
      def d = code - load64(t, _L_FIRST + k * 8)
      if d >= 0 && d < load64(t, _L_COUNTS + k * 8) {
         return load32(t, _L_SYMBOLS + (load64(t, _L_OFFSETS + k * 8) + d) * 4)
      }
      k += 1
   }
   _fail(s)
   0
}

fn _l_read_tree(ptr s, int n) ptr {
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
      while i < n && max_codes > 0 && !_failed(s) {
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
   if _failed(s) { return 0 }
   _tree(lens, n)
}

fn _prefix(ptr s, int code) int {
   if code < 4 { return code + 1 }
   def n = (code - 2) >> 1
   (((2 + (code & 1)) << n) + _bits(s, n) + 1)
}

mut ptr _l_plane = 0

;; Spatial distance codes ordered by the VP8L format (120 entries).
fn _distance(int code, int w) int {
   if code > 120 { return code - 120 }
   if !_l_plane {
      def values = [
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
      def ptr t = zalloc(128)
      mut i = 0
      while i < 120 {
         store8(t, int(values[i]), i)
         i += 1
      }
      _l_plane = t
   }
   def int p = load8(_l_plane, code - 1)
   def d = (p >> 4) * w + 8 - (p & 15)
   d < 1 ? 1 : d
}

fn _l_add(int a, int b) int {
   (((a & 0x00ff00ff) + (b & 0x00ff00ff)) & 0x00ff00ff) |
   (((a & 0xff00ff00) + (b & 0xff00ff00)) & 0xff00ff00)
}

fn _stream(ptr s, int w, int h, bool top) any {
   mut cb = 0
   if _bits(s, 1) {
      cb = _bits(s, 4)
      if cb < 1 || cb > 11 { return 0 }
   }
   def cn = cb ? (1 << cb) : 0
   mut ptr cache = 0
   if cn { cache = zalloc(cn * 4)
      if !cache { return 0 } }
   defer { if cache { free(cache) } }
   mut ptr meta = 0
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
      if !g || !r || !b || !a || !d || _failed(s) { return 0 }
      store64(trees, g, i * 40)
      store64(trees, r, i * 40 + 8)
      store64(trees, b, i * 40 + 16)
      store64(trees, a, i * 40 + 24)
      store64(trees, d, i * 40 + 32)
      i += 1
   }
   def ptr out = malloc(w * h * 4 + 32)
   if !out { return 0 }
   i = 0
   while i < w * h && !_failed(s) {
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
         if distance > i || distance < 1 || run > w * h - i { _fail(s)
            break }
      } else {
         if g - 280 >= cn { _fail(s)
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
   if _failed(s) { free(out)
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

fn _inverse_predict(ptr pix, int w, int h, ptr map, int bits, int mw) bool {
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

fn _inverse_color(ptr pix, int w, int h, ptr map, int bits, int mw) {
   mut y = 0
   while y < h {
      mut x = 0
      while x < w {
         def i = (y*w+x)*4
         def int m = load32(map,((y >> bits)*mw+(x >> bits))*4)
         def int p = load32(pix,i)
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

fn _l_push_transform(ptr t, int i, int kind, int width, int count, int bits, ptr owned) {
   store64(t, kind, i * 40)
   store64(t, width, i * 40 + 8)
   store64(t, count, i * 40 + 16)
   store64(t, bits, i * 40 + 24)
   store64(t, owned, i * 40 + 32)
}

fn decode_lossless(str data, int offset, int size) any {
   if offset < 0 || size < 5 || offset + size > data.len || load8(data, offset) != 0x2f { return 0 }
   def ptr s = zalloc(32)
   if !s { return 0 }
   defer { free(s) }
   store64(s, data, 0)
   store64(s, (offset + 1) * 8, 8)
   store64(s, (offset + size) * 8, 16)
   def w = 1 + _bits(s, 14)
   def h = 1 + _bits(s, 14)
   _bits(s, 1)
   def ver = _bits(s, 3)
   if ver || w * h > 16777216 { return 0 }
   def tree_mark = _l_tree_count
   defer { _l_release_trees(tree_mark) }
   mut cw = w
   mut ptr palette = 0
   mut pack = 0
   mut seen = 0
   ;; Up to four transforms, five i64 each: kind, width, count or map width,
   ;; pack or bits, owned map/palette pointer.
   def ptr transforms = zalloc(4 * 40)
   if !transforms { return 0 }
   mut tcount = 0
   defer {
      mut j = 0
      while j < tcount {
         def ptr map = load64(transforms, j * 40 + 32)
         if map { free(map) }
         j += 1
      }
      free(transforms)
   }
   while _bits(s, 1) && !_failed(s) {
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
         _l_push_transform(transforms, tcount, kind, cw, n, pack, palette)
         tcount += 1
         cw = (cw + (1 << pack) - 1) >> pack
      } elif kind == 2 {
         _l_push_transform(transforms, tcount, kind, cw, 0, 0, 0)
         tcount += 1
      } else {
         def bits = 2 + _bits(s,3)
         def mw = (cw + (1 << bits)-1) >> bits
         def mh = (h + (1 << bits)-1) >> bits
         def ptr map = _stream(s,mw,mh,false)
         if !map { return 0 }
         _l_push_transform(transforms, tcount, kind, cw, mw, bits, map)
         tcount += 1
      }
   }
   mut ptr pix = _stream(s, cw, h, true)
   if !pix { return 0 }
   mut ti = tcount - 1
   while ti >= 0 {
      def int tk = load64(transforms, ti * 40)
      if tk == 3 {
         def int tw = load64(transforms, ti * 40 + 8)
         def int tn = load64(transforms, ti * 40 + 16)
         def int tb = load64(transforms, ti * 40 + 24)
         def ptr expanded = malloc(tw * h * 4 + 32)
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
      } elif tk == 0 {
         def int bits = load64(transforms, ti * 40 + 24)
         def int mw = load64(transforms, ti * 40 + 16)
         def ptr map = load64(transforms, ti * 40 + 32)
         if !_inverse_predict(pix,cw,h,map,bits,mw) {
            free(pix)
            return 0
         }
      } elif tk == 1 {
         def int bits = load64(transforms, ti * 40 + 24)
         def int mw = load64(transforms, ti * 40 + 16)
         def ptr map = load64(transforms, ti * 40 + 32)
         _inverse_color(pix,cw,h,map,bits,mw)
      } else {
         mut j = 0
         while j < cw*h {
            def int p = load32(pix, j*4)
            def g = (p >> 8) & 255
            store32(pix, _l_add(p, (g << 16) | g), j*4)
            j += 1
         }
      }
      ti -= 1
   }
   mut j = 0
   while j < w*h {
      def int p = load32(pix, j*4)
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

;; ---- lossy VP8 encoder (formerly vp8enc) ----
def _ve_kf_bmode_prob = [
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

def _ve_coeff_update_probs = [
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

fn _ve_coeff_update_probs() list {
   "Returns the normative VP8 coefficient-probability update flag probabilities."
   _ve_coeff_update_probs
}

def _ve_default_coeff_probs = [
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

def _ve_dc_qlookup = [
   4, 5, 6, 7, 8, 9, 10, 10, 11, 12, 13, 14, 15, 16, 17, 17, 18, 19, 20, 20, 21, 21, 22, 22,
   23, 23, 24, 25, 25, 26, 27, 28, 29, 30, 31, 32, 33, 34, 35, 36, 37, 37, 38, 39, 40, 41, 42, 43,
   44, 45, 46, 46, 47, 48, 49, 50, 51, 52, 53, 54, 55, 56, 57, 58, 59, 60, 61, 62, 63, 64, 65, 66,
   67, 68, 69, 70, 71, 72, 73, 74, 75, 76, 76, 77, 78, 79, 80, 81, 82, 83, 84, 85, 86, 87, 88, 89,
   91, 93, 95, 96, 98, 100, 101, 102, 104, 106, 108, 110, 112, 114, 116, 118, 122, 124, 126, 128, 130, 132, 134, 136,
   138, 140, 143, 145, 148, 151, 154, 157
]

def _ve_ac_qlookup = [
   4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27,
   28, 29, 30, 31, 32, 33, 34, 35, 36, 37, 38, 39, 40, 41, 42, 43, 44, 45, 46, 47, 48, 49, 50, 51,
   52, 53, 54, 55, 56, 57, 58, 60, 62, 64, 66, 68, 70, 72, 74, 76, 78, 80, 82, 84, 86, 88, 90, 92,
   94, 96, 98, 100, 102, 104, 106, 108, 110, 112, 114, 116, 119, 122, 125, 128, 131, 134, 137, 140, 143, 146, 149, 152,
   155, 158, 161, 164, 167, 170, 173, 177, 181, 185, 189, 193, 197, 201, 205, 209, 213, 217, 221, 225, 229, 234, 239, 245,
   249, 254, 259, 264, 269, 274, 279, 284
]

def _ve_bands = [0,1,2,3,6,4,5,6,6,6,6,6,6,6,6,7]
def _ve_zig = [0,1,4,8,5,2,3,6,9,12,13,10,7,11,14,15]
def _ve_btree = [0,2,-1,4,-2,6,8,12,-3,10,-5,-6,-4,14,-7,16,-8,-9]
def _ve_segment_tree = [2,4,0,-1,-2,-3]
def _ve_ytree = [-4,2,4,6,0,-1,-2,-3]
def _ve_utree = [0,2,-1,4,-2,-3]
def _ve_yp = [145,156,163,128]
def _ve_up = [142,114,183]
def _ve_catbase = [5,7,11,19,35,67]
def _ve_cats = [[159],[165,145],[173,148,140],[176,155,140,135],[180,157,141,134,130],[254,254,243,230,196,177,153,140,133,130,129]]

@inline
fn _ve_ig(int p, int i) int { load64_i(p, i * 8) }

@inline
fn _ve_is(int p, int i, int v) { store64_i(p, v, i * 8) }
mut any _ve_VP8_TREE_B = 0
mut any _ve_VP8_BTREE_B = 0
mut any _ve_VP8_SEGTREE_B = 0
mut any _ve_VP8_YTREE_B = 0
mut any _ve_VP8_UTREE_B = 0
mut any _ve_VP8_BANDS_B = 0
mut any _ve_VP8_ZIG_B = 0
mut any _ve_VP8_YP_B = 0
mut any _ve_VP8_UP_B = 0
mut any _ve_VP8_CATBASE_B = 0
mut any _ve_VP8_KFB_B = 0
mut any _ve_VP8_CAT_OFF_B = 0
mut any _ve_VP8_CAT_LEN_B = 0
mut any _ve_VP8_CAT_PROB_B = 0
mut any _ve_VP8_DCQ_B = 0
mut any _ve_VP8_ACQ_B = 0
mut any _ve_VP8_DEF_PROBS_B = 0
mut any _ve_VP8_FDCT_B = 0
mut any _ve_VP8_WHT_B = 0
mut any _ve_VP8_TOK_BITS_B = 0
mut any _ve_VP8_TOK_OFF_B = 0
mut any _ve_VP8_TOK_LEN_B = 0
mut any _ve_VP8_TOK_NODES_B = 0

fn _ve_vp8_copy_list(list src) any {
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

fn _ve_vp8_ensure_tables() bool {
   if _ve_VP8_TREE_B != 0 { return true }
   def t1 = _ve_vp8_copy_list(_ve_tree)
   def t2 = _ve_vp8_copy_list(_ve_btree)
   def t3 = _ve_vp8_copy_list(_ve_segment_tree)
   def t4 = _ve_vp8_copy_list(_ve_ytree)
   def t5 = _ve_vp8_copy_list(_ve_utree)
   def t6 = _ve_vp8_copy_list(_ve_bands)
   def t7 = _ve_vp8_copy_list(_ve_zig)
   def t8 = _ve_vp8_copy_list(_ve_yp)
   def t9 = _ve_vp8_copy_list(_ve_up)
   def t10 = _ve_vp8_copy_list(_ve_catbase)
   def t11 = _ve_vp8_copy_list(_ve_kf_bmode_prob)
   def t12 = _ve_vp8_copy_list(_ve_dc_qlookup)
   def t13 = _ve_vp8_copy_list(_ve_ac_qlookup)
   def t14 = _ve_vp8_copy_list(_ve_default_coeff_probs)
   def t15 = _ve_vp8_copy_list(_ve_fdct_matrix)
   def t16 = _ve_vp8_copy_list(_ve_wht_matrix)
   def t17 = _ve_vp8_copy_list(_ve_token_bits)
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
      def list ps = _ve_cats[ci]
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
      def list ns = _ve_token_nodes[ci]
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
   _ve_VP8_TREE_B = t1
   _ve_VP8_BTREE_B = t2
   _ve_VP8_SEGTREE_B = t3
   _ve_VP8_YTREE_B = t4
   _ve_VP8_UTREE_B = t5
   _ve_VP8_BANDS_B = t6
   _ve_VP8_ZIG_B = t7
   _ve_VP8_YP_B = t8
   _ve_VP8_UP_B = t9
   _ve_VP8_CATBASE_B = t10
   _ve_VP8_KFB_B = t11
   _ve_VP8_DCQ_B = t12
   _ve_VP8_ACQ_B = t13
   _ve_VP8_DEF_PROBS_B = t14
   _ve_VP8_FDCT_B = t15
   _ve_VP8_WHT_B = t16
   _ve_VP8_TOK_BITS_B = t17
   _ve_VP8_CAT_OFF_B = co
   _ve_VP8_CAT_LEN_B = cl
   _ve_VP8_CAT_PROB_B = cp
   _ve_VP8_TOK_OFF_B = to
   _ve_VP8_TOK_LEN_B = tl
   _ve_VP8_TOK_NODES_B = tn
   true
}

fn _ve_vp8_clip(int v,int hi) int {
   if v < 0 { return 0 }
   if v > hi { return hi }
   v
}

fn _ve_idct_into(int c, int t, int o) {
   mut int i = 0
   while i < 4 {
      def int c0 = _ve_ig(c, i)
      def int c4 = _ve_ig(c, i + 4)
      def int c8 = _ve_ig(c, i + 8)
      def int c12 = _ve_ig(c, i + 12)
      def int a = c0 + c8
      def int b = c0 - c8
      def int cc = ((c4 * 35468) >> 16) - c12 - ((c12 * 20091) >> 16)
      def int d = c4 + ((c4 * 20091) >> 16) + ((c12 * 35468) >> 16)
      _ve_is(t, i, a + d)
      _ve_is(t, i + 4, b + cc)
      _ve_is(t, i + 8, b - cc)
      _ve_is(t, i + 12, a - d)
      i += 1
   }
   i = 0
   while i < 16 {
      def int t0 = _ve_ig(t, i)
      def int t1 = _ve_ig(t, i + 1)
      def int t2 = _ve_ig(t, i + 2)
      def int t3 = _ve_ig(t, i + 3)
      def int a = t0 + t2
      def int b = t0 - t2
      def int cc = ((t1 * 35468) >> 16) - t3 - ((t3 * 20091) >> 16)
      def int d = t1 + ((t1 * 20091) >> 16) + ((t3 * 35468) >> 16)
      _ve_is(o, i, (a + d + 4) >> 3)
      _ve_is(o, i + 1, (b + cc + 4) >> 3)
      _ve_is(o, i + 2, (b - cc + 4) >> 3)
      _ve_is(o, i + 3, (a - d + 4) >> 3)
      i += 4
   }
}

fn _ve_iwht_into(int c, int t, int o) {
   mut int x = 0
   while x < 4 {
      def int c0 = _ve_ig(c, x)
      def int c4 = _ve_ig(c, 4 + x)
      def int c8 = _ve_ig(c, 8 + x)
      def int c12 = _ve_ig(c, 12 + x)
      def int a = c0 + c12
      def int b = c4 + c8
      def int cc = c4 - c8
      def int d = c0 - c12
      _ve_is(t, x, a + b)
      _ve_is(t, 4 + x, cc + d)
      _ve_is(t, 8 + x, a - b)
      _ve_is(t, 12 + x, d - cc)
      x += 1
   }
   mut int y = 0
   while y < 4 {
      def int i = y * 4
      def int t0 = _ve_ig(t, i)
      def int t1 = _ve_ig(t, i + 1)
      def int t2 = _ve_ig(t, i + 2)
      def int t3 = _ve_ig(t, i + 3)
      def int a = t0 + t3
      def int b = t1 + t2
      def int cc = t1 - t2
      def int d = t0 - t3
      _ve_is(o, i, (a + b + 3) >> 3)
      _ve_is(o, i + 1, (cc + d + 3) >> 3)
      _ve_is(o, i + 2, (a - b + 3) >> 3)
      _ve_is(o, i + 3, (d - cc + 3) >> 3)
      y += 1
   }
}

fn _ve_predict(int p,int stride,int x,int y,int n,int mode,bool small) bool {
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
            v = _ve_vp8_clip(a_val + b_val - corner, 255)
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

fn _ve_add(int p,int stride,int x,int y,int c,int t,int o) {
   _ve_idct_into(c, t, o)
   mut int i = 0
   while i < 16 {
      def int j = (y+(i>>2))*stride+x+(i&3)
      store8(p, _ve_vp8_clip(load8(p, j) + _ve_ig(o, i), 255), j)
      i += 1
   }
}

fn _ve_abs(int v) int {
   if v<0 { return -v }
   v
}

fn _ve_carry(any out, int pos) {
   mut p = pos-1
   while p >= 0 && load8(out,p) == 255 {
      store8(out,0,p)
      p -= 1
   }
   if p >= 0 { store8(out,load8(out,p)+1,p) }
}

fn _ve_bool(any out, list s, int prob, int value) {
   def split = 1 + (((int(s[0])-1)*prob)>>8)
   if value {
      s[1] = (int(s[1])+split)&0xffffffff
      s[0] = int(s[0])-split
   } else { s[0] = split }
   while int(s[0]) < 128 {
      s[0] = int(s[0])<<1
      if int(s[1]) & 0x80000000 { _ve_carry(out,int(s[3])) }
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

fn _ve_literal(any out, list s, int value, int n) {
   mut i = n-1
   while i >= 0 {
      _ve_bool(out,s,128,(value>>i)&1)
      i -= 1
   }
}

fn _ve_enc_signed(any out, list s, int value, int n) {
   _ve_bool(out,s,128,value != 0 ? 1 : 0)
   if value != 0 {
      _ve_literal(out,s,value,n)
      _ve_bool(out,s,128,value < 0 ? 1 : 0)
   }
}

fn _ve_flush(any out, list s) int {
   mut c = int(s[2])
   mut v = int(s[1])
   if v & (1 << (32-c)) { _ve_carry(out,int(s[3])) }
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

def _ve_fdct_matrix = [512,512,512,512,669,277,-277,-669,512,-512,-512,512,277,-669,669,-277]
def _ve_wht_matrix = [1,1,1,1,1,1,-1,-1,1,-1,-1,1,1,-1,1,-1]
def _ve_token_nodes = [[0,1],[0,1,2],[0,1,2,3,4],[0,1,2,3,4,5],[0,1,2,3,4,5],[0,1,2,3,6,7],[0,1,2,3,6,7],[0,1,2,3,6,8,9],[0,1,2,3,6,8,9],[0,1,2,3,6,8,10],[0,1,2,3,6,8,10],[0]]
def _ve_token_bits = [2,6,28,58,59,60,61,124,125,126,127,0]

fn _ve_round_div(int v,int d) int {
   v < 0 ? -((-v+d/2)/d) : (v+d/2)/d
}

fn _ve_forward_into(int p,int source,int stride,int x,int y,int horizontal,int c,int fdct_m) {
   mut int k = 0
   while k < 16 {
      mut int sum = 0
      mut int j = 0
      while j < 4 {
         def int at = (y+(k>>2))*stride+x+j
         sum += (load8(source, at)-load8(p, at))*_ve_ig(fdct_m, (k&3)*4+j)
         j += 1
      }
      _ve_is(horizontal, k, sum)
      k += 1
   }
   k = 0
   while k < 16 {
      mut int sum = 0
      mut int j = 0
      while j < 4 {
         sum += _ve_ig(horizontal, j*4+(k&3))*_ve_ig(fdct_m, (k>>2)*4+j)
         j += 1
      }
      _ve_is(c, k, _ve_round_div(sum,524288))
      k += 1
   }
}

fn _ve_fwht_into(int dc, int c, int wht_m) {
   mut int k = 0
   while k < 16 {
      mut int sum = 0
      mut int j = 0
      while j < 16 {
         sum += _ve_ig(dc, j)*_ve_ig(wht_m, (k>>2)*4+(j>>2))*_ve_ig(wht_m, (k&3)*4+(j&3))
         j += 1
      }
      _ve_is(c, k, _ve_round_div(sum,2))
      k += 1
   }
}

fn _ve_write_token(any out,list s,int base,int token,int prevzero,int def_probs,int tok_bits,int tok_off,int tok_len,int tok_nodes) {
   def int off = _ve_ig(tok_off, token)
   def int nlen = _ve_ig(tok_len, token)
   def int bits = _ve_ig(tok_bits, token)
   mut int j = prevzero
   while j < nlen {
      _ve_bool(out,s,_ve_ig(def_probs, base+_ve_ig(tok_nodes, off+j)),(bits>>(nlen-1-j))&1)
      j += 1
   }
}

fn _ve_encode_coeff(any out,list s,int c,int plane,int ctx,int start,int dc,int ac,int zig,int bands,int catbase,int cat_off,int cat_len,int cat_prob,int def_probs,int tok_bits,int tok_off,int tok_len,int tok_nodes) int {
   mut int last = -1
   mut int i = start
   while i < 16 {
      def int k = _ve_ig(zig, i)
      def int step = i==0 ? dc : ac
      ;; VP8 category 6 has eleven magnitude-extension bits.
      def int quantized = _ve_round_div(_ve_ig(c, k),step)
      def int clamped = max(-2114,min(2114,quantized))
      _ve_is(c, k, clamped)
      if clamped != 0 { last = i }
      i += 1
   }
   mut int prevzero = 0
   i = start
   while i < 16 {
      def int base = ((plane*8+_ve_ig(bands, i))*3+ctx)*11
      if i > last {
         _ve_write_token(out,s,base,11,0,def_probs,tok_bits,tok_off,tok_len,tok_nodes)
         break
      }
      def int k = _ve_ig(zig, i)
      def int v = _ve_ig(c, k)
      def int mag = _ve_abs(v)
      mut int token = mag
      if mag >= 5 {
         token = 5
         while token < 10 {
            if mag < _ve_ig(catbase, token-4) { break }
            token += 1
         }
      }
      _ve_write_token(out,s,base,token,prevzero,def_probs,tok_bits,tok_off,tok_len,tok_nodes)
      if token >= 5 {
         def int coff = _ve_ig(cat_off, token-5)
         def int clen = _ve_ig(cat_len, token-5)
         def int extra = mag-_ve_ig(catbase, token-5)
         mut int j = 0
         while j < clen {
            _ve_bool(out,s,_ve_ig(cat_prob, coff+j),(extra>>(clen-1-j))&1)
            j += 1
         }
      }
      prevzero = 0
      if mag == 0 { ctx = 0 prevzero = 1 }
      else {
         _ve_bool(out,s,128,v<0?1:0)
         ctx = mag==1?1:2
      }
      _ve_is(c, k, v*(i==0?dc:ac))
      i += 1
   }
   last >= start ? 1 : 0
}

fn _ve_context(int marks,int stride,int x,int y) int {
   (x>0?load8(marks, y*stride+x-1):0)+(y>0?load8(marks, (y-1)*stride+x):0)
}

fn _ve_encode(any img, list _ve_coeff_update_probs, int quality=75) any {
   "Encodes RGB/RGBA8 as native VP8 with an exact uncompressed ALPH plane when needed."
   if !is_dict(img) { return 0 }
   def w = int(img.get("width",0))
   def h = int(img.get("height",0))
   def ch = int(img.get("channels",0))
   def any data = img.get("data",0)
   if w<1 || h<1 || w>16383 || h>16383 || w*h>16777216 || (ch!=3 && ch!=4) || !is_str(data) { return 0 }
   if !_ve_vp8_ensure_tables() { return 0 }
   def int zig_b = int(_ve_VP8_ZIG_B)
   def int bands_b = int(_ve_VP8_BANDS_B)
   def int catbase_b = int(_ve_VP8_CATBASE_B)
   def int cat_off_b = int(_ve_VP8_CAT_OFF_B)
   def int cat_len_b = int(_ve_VP8_CAT_LEN_B)
   def int cat_prob_b = int(_ve_VP8_CAT_PROB_B)
   def int def_probs_b = int(_ve_VP8_DEF_PROBS_B)
   def int fdct_b = int(_ve_VP8_FDCT_B)
   def int wht_b = int(_ve_VP8_WHT_B)
   def int tok_bits_b = int(_ve_VP8_TOK_BITS_B)
   def int tok_off_b = int(_ve_VP8_TOK_OFF_B)
   def int tok_len_b = int(_ve_VP8_TOK_LEN_B)
   def int tok_nodes_b = int(_ve_VP8_TOK_NODES_B)
   def str pixels = data
   if pixels.len!=w*h*ch || _ve_coeff_update_probs.len!=1056 || quality<0 || quality>100 { return 0 }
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
   while zi < chroma_sz { _ve_is(uacc, zi, 0) _ve_is(vacc, zi, 0) zi += 1 }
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
         store8(ys, _ve_vp8_clip(((66*r+129*g+25*b+128)>>8)+16,255), yy*stride+xx)
         def ci=(yy>>1)*cs+(xx>>1)
         _ve_is(uacc, ci, _ve_ig(uacc, ci)+(-38*r-74*g+112*b))
         _ve_is(vacc, ci, _ve_ig(vacc, ci)+(112*r-94*g-18*b))
         xx+=1
      }
      yy+=1
   }
   mut i=0
   while i<chroma_sz {
      store8(us, _ve_vp8_clip(((_ve_ig(uacc, i)+512)>>10)+128,255), i)
      store8(vs, _ve_vp8_clip(((_ve_ig(vacc, i)+512)>>10)+128,255), i)
      i+=1
   }
   def q=100-quality
   def dq=int(_ve_dc_qlookup[q])
   def aq=int(_ve_ac_qlookup[q])
   def y2dq=dq*2
   def y2aq=aq*155/100<8?8:aq*155/100
   def first=zalloc(4096+mbw*mbh*4)
   def tokens=zalloc(4096+mbw*mbh*2048)
   if !first || !tokens { free(first,tokens) return 0 }
   mut s = [255,0,24,0]
   ;; Keyframe color space/clamping, segmentation, simple filter, no loop
   ;; filter deltas, one token partition, quality-derived qindex, no deltas.
   _ve_bool(first,s,128,0)
   _ve_bool(first,s,128,0)
   _ve_bool(first,s,128,0)
   _ve_bool(first,s,128,1)
   _ve_literal(first,s,0,6)
   _ve_literal(first,s,0,3)
   _ve_bool(first,s,128,0)
   _ve_literal(first,s,0,2)
   _ve_literal(first,s,q,7)
   _ve_enc_signed(first,s,0,4)
   _ve_enc_signed(first,s,0,4)
   _ve_enc_signed(first,s,0,4)
   _ve_enc_signed(first,s,0,4)
   _ve_enc_signed(first,s,0,4)
   _ve_bool(first,s,128,0)
   ;; All 1056 coefficient probability updates are absent.
   mut j = 0
   while j < 1056 {
      _ve_bool(first,s,int(_ve_coeff_update_probs[j]),0)
      j += 1
   }
   _ve_bool(first,s,128,0) ;; no skip flag
   mut t=[255,0,24,0]
   mut my=0
   while my<mbh {
      mut mx=0
      while mx<mbw {
         _ve_bool(first,s,145,1)
         _ve_bool(first,s,156,0)
         _ve_bool(first,s,163,0)
         _ve_bool(first,s,142,0)
         _ve_predict(y,stride,mx*16,my*16,16,0,false)
         i=0
         while i<16 {
            _ve_forward_into(y,ys,stride,mx*16+(i&3)*4,my*16+(i>>2)*4,hor_buf,c_buf,fdct_b)
            _ve_is(dc_buf, i, _ve_ig(c_buf, 0))
            mut int k = 0
            while k < 16 { _ve_is(blks_buf, i * 16 + k, _ve_ig(c_buf, k)) k += 1 }
            i+=1
         }
         _ve_fwht_into(dc_buf, y2_buf, wht_b)
         def m=my*mbw+mx
         store8(nz_y2, _ve_encode_coeff(tokens,t,y2_buf,1,_ve_context(nz_y2,mbw,mx,my),0,y2dq,y2aq,zig_b,bands_b,catbase_b,cat_off_b,cat_len_b,cat_prob_b,def_probs_b,tok_bits_b,tok_off_b,tok_len_b,tok_nodes_b), m)
         _ve_iwht_into(y2_buf, st, rdc_buf)
         i=0
         while i<16 {
            def bx=mx*4+(i&3)
            def by=my*4+(i>>2)
            mut int k = 0
            while k < 16 { _ve_is(c_buf, k, _ve_ig(blks_buf, i * 16 + k)) k += 1 }
            store8(nz_y, _ve_encode_coeff(tokens,t,c_buf,0,_ve_context(nz_y,mbw*4,bx,by),1,dq,aq,zig_b,bands_b,catbase_b,cat_off_b,cat_len_b,cat_prob_b,def_probs_b,tok_bits_b,tok_off_b,tok_len_b,tok_nodes_b), by*mbw*4+bx)
            _ve_is(c_buf, 0, _ve_ig(rdc_buf, i))
            _ve_add(y,stride,bx*4,by*4,c_buf,st,so)
            i+=1
         }
         mut plane=0
         while plane<2 {
            def int buf=plane==0?u:v
            def int src=plane==0?us:vs
            def int marks=plane==0?nz_u:nz_v
            _ve_predict(buf,cs,mx*8,my*8,8,0,false)
            i=0
            while i<4 {
               def bx=mx*2+(i&1)
               def by=my*2+(i>>1)
               _ve_forward_into(buf,src,cs,bx*4,by*4,hor_buf,c_buf,fdct_b)
               store8(marks, _ve_encode_coeff(tokens,t,c_buf,2,_ve_context(marks,mbw*2,bx,by),0,dq,aq,zig_b,bands_b,catbase_b,cat_off_b,cat_len_b,cat_prob_b,def_probs_b,tok_bits_b,tok_off_b,tok_len_b,tok_nodes_b), by*mbw*2+bx)
               _ve_add(buf,cs,bx*4,by*4,c_buf,st,so)
               i+=1
            }
            plane+=1
         }
         mx+=1
      }
      my+=1
   }
   def coded_first_size=_ve_flush(first,s)
   def first_size=coded_first_size+4
   def token_size=_ve_flush(tokens,t)+4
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

fn _ve_tree(ptr lengths, int n) any {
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

#main {
   def data = "9002009d012a0300020000c01225a80274470064807e8002dd9f393a8000fefe2e7ff886fffed7ff8eb1ffbfce9f7fddfa2d32ffd6121fbc4a8898225deffeaf4ffc53cae91d3fffc80ffffabd3ff14f2ba474ffc5d1fe78e213bb507e78e21388c00000".unhex
   def ptr = malloc(data.len + 32)
   mut i = 0
   while i < data.len {
      store8(ptr, data[i], i)
      i += 1
   }
   def input = init_str(ptr, data.len)
   def img = decode(input, 0, input.len)
   assert(img, "native VP8 keyframe")
   assert(img["width"] == 3 && img["height"] == 2, "VP8 dimensions")
   assert(img["channels"] == 4 && img["data"].len == 24, "VP8 RGBA output")
   def expected = [108,73,5,255,171,145,122,255,31,25,88,255,255,223,155,255,89,64,40,255,0,0,53,255]
   i = 0
   while i < 24 {
      assert(load8(img["data"], i) == int(expected[i]), "VP8 RGBA channel " + to_str(i))
      i += 1
   }
   assert(!decode(input, 0, 9), "truncated VP8 keyframe rejected")
   print("✓ core.math.parse.data.vp8 self-test passed")
}
