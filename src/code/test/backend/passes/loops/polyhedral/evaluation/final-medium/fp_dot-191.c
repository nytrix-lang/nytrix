/*
 * C evaluation fixture for the bounded polyhedral optimizer.
 */
long kernel(long seed){double a[36481],b[36481],c[36481];for(long i=0;i<191;i++)for(long j=0;j<191;j++){a[i*191+j]=(i+j+seed)&15;b[i*191+j]=(i*3+j)&7;c[i*191+j]=0;}for(long i=0;i<191;i++)for(long j=0;j<191;j++)for(long k=0;k<191;k++)c[i*191+j]+=a[i*191+k]*b[j*191+k];long sum=0;for(long i=0;i<191;i++)for(long j=0;j<191;j++)sum+=(long)c[i*191+j]*(i+j+1);return sum;}
