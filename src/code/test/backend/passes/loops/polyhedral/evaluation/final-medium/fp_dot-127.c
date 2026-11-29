/*
 * C evaluation fixture for the bounded polyhedral optimizer.
 */
long kernel(long seed){double a[16129],b[16129],c[16129];for(long i=0;i<127;i++)for(long j=0;j<127;j++){a[i*127+j]=(i+j+seed)&15;b[i*127+j]=(i*3+j)&7;c[i*127+j]=0;}for(long i=0;i<127;i++)for(long j=0;j<127;j++)for(long k=0;k<127;k++)c[i*127+j]+=a[i*127+k]*b[j*127+k];long sum=0;for(long i=0;i<127;i++)for(long j=0;j<127;j++)sum+=(long)c[i*127+j]*(i+j+1);return sum;}
