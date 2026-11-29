/*
 * C evaluation fixture for the bounded polyhedral optimizer.
 */
long kernel(long seed){double a[9216],b[9216],c[9216];for(long i=0;i<96;i++)for(long j=0;j<96;j++){a[i*96+j]=(i+j+seed)&15;b[i*96+j]=(i*3+j)&7;c[i*96+j]=0;}for(long i=0;i<96;i++)for(long j=0;j<96;j++)for(long k=0;k<96;k++)c[i*96+j]+=a[i*96+k]*b[j*96+k];long sum=0;for(long i=0;i<96;i++)for(long j=0;j<96;j++)sum+=(long)c[i*96+j]*(i+j+1);return sum;}
