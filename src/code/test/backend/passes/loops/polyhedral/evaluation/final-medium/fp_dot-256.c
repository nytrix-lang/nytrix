/*
 * C evaluation fixture for the bounded polyhedral optimizer.
 */
long kernel(long seed){double a[65536],b[65536],c[65536];for(long i=0;i<256;i++)for(long j=0;j<256;j++){a[i*256+j]=(i+j+seed)&15;b[i*256+j]=(i*3+j)&7;c[i*256+j]=0;}for(long i=0;i<256;i++)for(long j=0;j<256;j++)for(long k=0;k<256;k++)c[i*256+j]+=a[i*256+k]*b[j*256+k];long sum=0;for(long i=0;i<256;i++)for(long j=0;j<256;j++)sum+=(long)c[i*256+j]*(i+j+1);return sum;}
