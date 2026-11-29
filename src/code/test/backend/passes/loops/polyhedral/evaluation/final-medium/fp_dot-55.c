/*
 * C evaluation fixture for the bounded polyhedral optimizer.
 */
long kernel(long seed){double a[3025],b[3025],c[3025];for(long i=0;i<55;i++)for(long j=0;j<55;j++){a[i*55+j]=(i+j+seed)&15;b[i*55+j]=(i*3+j)&7;c[i*55+j]=0;}for(long i=0;i<55;i++)for(long j=0;j<55;j++)for(long k=0;k<55;k++)c[i*55+j]+=a[i*55+k]*b[j*55+k];long sum=0;for(long i=0;i<55;i++)for(long j=0;j<55;j++)sum+=(long)c[i*55+j]*(i+j+1);return sum;}
